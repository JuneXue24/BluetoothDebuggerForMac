import Foundation

// MARK: - High-Frequency Waveform Min-Max Pixel-Bucket Decimator

struct DecimatedColumn: Equatable {
    let xFraction: Double
    let minVal: Double
    let maxVal: Double
}

enum WaveformDecimator {
    /// O(N) single-pass min-max envelope decimation with zero intermediate slice allocations.
    /// Produces at most `maxBuckets` columns preserving sharp peaks and valleys.
    static func decimate(_ values: [Double], maxBuckets: Int) -> (min: Double, max: Double, columns: [DecimatedColumn])? {
        let count = values.count
        guard count > 0, maxBuckets > 0 else { return nil }
        let buckets = min(count, max(1, min(4096, maxBuckets)))
        var globalMin = Double.infinity
        var globalMax = -Double.infinity
        for v in values where v.isFinite {
            if v < globalMin { globalMin = v }
            if v > globalMax { globalMax = v }
        }
        guard globalMin.isFinite, globalMax.isFinite else { return nil }

        var columns: [DecimatedColumn] = []
        columns.reserveCapacity(buckets)
        if count <= buckets {
            let denom = Double(max(1, count - 1))
            for i in 0..<count {
                let v = values[i]
                guard v.isFinite else { continue }
                columns.append(DecimatedColumn(xFraction: Double(i) / denom, minVal: v, maxVal: v))
            }
            return (globalMin, globalMax, columns)
        }

        let step = Double(count) / Double(buckets)
        let denom = Double(max(1, buckets - 1))
        for b in 0..<buckets {
            let loIdx = Int(Double(b) * step)
            let hiIdx = min(count, max(loIdx + 1, Int(Double(b + 1) * step)))
            var bMin = Double.infinity
            var bMax = -Double.infinity
            for i in loIdx..<hiIdx {
                let v = values[i]
                if v.isFinite {
                    if v < bMin { bMin = v }
                    if v > bMax { bMax = v }
                }
            }
            if bMin.isFinite && bMax.isFinite {
                columns.append(DecimatedColumn(xFraction: Double(b) / denom, minVal: bMin, maxVal: bMax))
            }
        }
        return (globalMin, globalMax, columns)
    }

    /// Downsample to a compact flat array (<= maxPoints) preserving peaks for report SVG previews.
    static func previewEnvelope(_ values: [Double], maxPoints: Int = 256) -> [Double] {
        guard !values.isEmpty, maxPoints >= 4 else { return [] }
        if values.count <= maxPoints { return values.filter(\.isFinite) }
        let buckets = max(2, maxPoints / 2)
        guard let result = decimate(values, maxBuckets: buckets) else { return [] }
        var out: [Double] = []
        out.reserveCapacity(result.columns.count * 2)
        for c in result.columns {
            out.append(c.minVal)
            if c.maxVal != c.minVal { out.append(c.maxVal) }
        }
        return Array(out.prefix(maxPoints))
    }
}

// MARK: - Cross-File Disk-Backed Streaming Playback (No 32768-Sample Merge Ceiling)

struct CaptureSegmentIndexEntry: Equatable {
    let url: URL
    let created: Date
    let firstByChannel: [UUID: UInt64]
    let countByChannel: [UUID: Int]
    let stoppedByChannel: [UUID: Bool]
    let errorByChannel: [UUID: String]
}

/// Indexes multiple contiguous disk segment files for the same capture run and streams
/// arbitrary playback windows through a bounded LRU cache without holding all segments in RAM.
final class StreamingCaptureReader {
    static let maxIndexedFiles = 64
    static let maxCachedSegments = 3

    let captureID: UUID
    let automationTask: UUID?
    let created: Date
    let channels: [AnalysisChannel]
    let segments: [CaptureSegmentIndexEntry]
    let firstSampleByChannel: [UUID: UInt64]
    let totalSamplesByChannel: [UUID: UInt64]

    private var cache: [URL: CaptureSnapshot] = [:]
    private var cacheOrder: [URL] = []
    private(set) var diskReads = 0

    private init(
        captureID: UUID,
        automationTask: UUID?,
        created: Date,
        channels: [AnalysisChannel],
        segments: [CaptureSegmentIndexEntry],
        firstSampleByChannel: [UUID: UInt64],
        totalSamplesByChannel: [UUID: UInt64]
    ) {
        self.captureID = captureID
        self.automationTask = automationTask
        self.created = created
        self.channels = channels
        self.segments = segments
        self.firstSampleByChannel = firstSampleByChannel
        self.totalSamplesByChannel = totalSamplesByChannel
    }

    var cachedSegmentCount: Int { cache.count }

    var totalDurationSeconds: Double {
        channels.map { ch in
            let count = totalSamplesByChannel[ch.id] ?? 0
            return Double(count) / max(0.001, ch.rate)
        }.max() ?? 0
    }

    static func open(urls: [URL], expectedCaptureID: UUID? = nil) throws -> StreamingCaptureReader {
        guard !urls.isEmpty, urls.count <= maxIndexedFiles else {
            throw EmbeddedError.invalid("分段文件数量须在 1～\(maxIndexedFiles) 之间")
        }
        var loaded: [(URL, CaptureSnapshot)] = []
        for url in urls {
            let snap = try CaptureArchive.load(url)
            guard let cid = snap.captureID else {
                throw EmbeddedError.invalid("分段缺少 captureID：\(url.lastPathComponent)")
            }
            if let expected = expectedCaptureID, cid != expected { continue }
            loaded.append((url, snap))
        }
        guard let firstSnap = loaded.first?.1, let runID = expectedCaptureID ?? firstSnap.captureID else {
            throw EmbeddedError.invalid("未找到匹配的采集分段")
        }
        let matching = loaded.filter { $0.1.captureID == runID }
        guard !matching.isEmpty else {
            throw EmbeddedError.invalid("未找到同一采集任务的分段")
        }
        let taskID = firstSnap.automationTask
        guard matching.allSatisfy({ $0.1.automationTask == taskID }) else {
            throw EmbeddedError.invalid("分段自动化任务 ID 不一致")
        }

        // Collect canonical channel configurations and verify immutability across all files.
        var channelMap: [UUID: AnalysisChannel] = [:]
        for (_, snap) in matching {
            for s in snap.series {
                if let existing = channelMap[s.id] {
                    guard existing == s.channel else {
                        throw EmbeddedError.invalid("跨文件通道配置发生变化，拒绝合并回放")
                    }
                } else {
                    channelMap[s.id] = s.channel
                }
            }
        }
        guard !channelMap.isEmpty, channelMap.count <= 8 else {
            throw EmbeddedError.invalid("通道数量无效或超限")
        }

        // Sort files chronologically by earliest sample index across channels.
        let ordered = matching.sorted { lhs, rhs in
            let lFirst = lhs.1.series.map(\.first).min() ?? 0
            let rFirst = rhs.1.series.map(\.first).min() ?? 0
            if lFirst != rFirst { return lFirst < rFirst }
            return lhs.1.created < rhs.1.created
        }

        var firstByChannel: [UUID: UInt64] = [:]
        var nextExpectedByChannel: [UUID: UInt64] = [:]
        var entries: [CaptureSegmentIndexEntry] = []

        for (url, snap) in ordered {
            var segFirst: [UUID: UInt64] = [:]
            var segCount: [UUID: Int] = [:]
            var segStopped: [UUID: Bool] = [:]
            var segError: [UUID: String] = [:]
            for s in snap.series {
                if let expected = nextExpectedByChannel[s.id] {
                    guard s.first == expected else {
                        throw EmbeddedError.invalid("跨文件分段存在缺口或重叠（期望 \(expected)，实际 \(s.first)）；拒绝伪造连续时间轴")
                    }
                } else {
                    firstByChannel[s.id] = s.first
                }
                nextExpectedByChannel[s.id] = s.first + UInt64(s.samples.count)
                segFirst[s.id] = s.first
                segCount[s.id] = s.samples.count
                segStopped[s.id] = s.stopped
                if let err = s.error { segError[s.id] = err }
            }
            entries.append(CaptureSegmentIndexEntry(
                url: url,
                created: snap.created,
                firstByChannel: segFirst,
                countByChannel: segCount,
                stoppedByChannel: segStopped,
                errorByChannel: segError
            ))
        }

        var totals: [UUID: UInt64] = [:]
        for id in channelMap.keys {
            let start = firstByChannel[id] ?? 0
            let end = nextExpectedByChannel[id] ?? start
            totals[id] = end >= start ? (end - start) : 0
        }

        let sortedChannels = channelMap.values.sorted { $0.id.uuidString < $1.id.uuidString }
        let earliestDate = ordered.map(\.1.created).min() ?? firstSnap.created
        return StreamingCaptureReader(
            captureID: runID,
            automationTask: taskID,
            created: earliestDate,
            channels: sortedChannels,
            segments: entries,
            firstSampleByChannel: firstByChannel,
            totalSamplesByChannel: totals
        )
    }

    private func loadSegment(_ url: URL) throws -> CaptureSnapshot {
        if let hit = cache[url] {
            if let idx = cacheOrder.firstIndex(of: url) {
                cacheOrder.remove(at: idx)
                cacheOrder.append(url)
            }
            return hit
        }
        let snap = try CaptureArchive.load(url)
        diskReads += 1
        cache[url] = snap
        cacheOrder.append(url)
        while cacheOrder.count > Self.maxCachedSegments {
            let evict = cacheOrder.removeFirst()
            cache.removeValue(forKey: evict)
        }
        return snap
    }

    func readWindow(channelID: UUID, startOffset: UInt64, maxCount: Int) throws -> (first: UInt64, samples: [Double], stopped: Bool, error: String?) {
        let clampedCount = max(1, min(32768, maxCount))
        guard let baseFirst = firstSampleByChannel[channelID],
              let total = totalSamplesByChannel[channelID],
              total > 0 else {
            return (0, [], true, nil)
        }
        let safeOffset = min(startOffset, total)
        let reqStart = baseFirst + safeOffset
        let reqEnd = min(baseFirst + total, reqStart + UInt64(clampedCount))
        guard reqStart < reqEnd else { return (reqStart, [], true, nil) }

        var out: [Double] = []
        out.reserveCapacity(Int(reqEnd - reqStart))
        var lastStopped = false
        var lastError: String? = nil

        for entry in segments {
            guard let sFirst = entry.firstByChannel[channelID],
                  let sCount = entry.countByChannel[channelID],
                  sCount > 0 else { continue }
            let sEnd = sFirst + UInt64(sCount)
            if sEnd <= reqStart { continue }
            if sFirst >= reqEnd { break }

            let snap = try loadSegment(entry.url)
            guard let series = snap.series.first(where: { $0.id == channelID }) else { continue }
            let lo = Int(max(reqStart, sFirst) - sFirst)
            let hi = Int(min(reqEnd, sEnd) - sFirst)
            if lo < hi && hi <= series.samples.count {
                out.append(contentsOf: series.samples[lo..<hi])
            }
            lastStopped = series.stopped
            lastError = series.error
        }
        return (reqStart, out, lastStopped, lastError)
    }

    func snapshotWindow(position: Double, zoom: Double, maxWindowSamples: Int = 16384) throws -> CaptureSnapshot {
        let clampedPos = min(1.0, max(0.0, position.isFinite ? position : 1.0))
        let clampedZoom = min(64.0, max(1.0, zoom.isFinite ? zoom : 1.0))
        var built: [CaptureSeries] = []
        for ch in channels {
            let total = totalSamplesByChannel[ch.id] ?? 0
            if total == 0 {
                built.append(CaptureSeries(channel: ch, first: firstSampleByChannel[ch.id] ?? 0, samples: [], stopped: true))
                continue
            }
            let windowLen = max(1, min(UInt64(max(1, min(32768, maxWindowSamples))), UInt64(max(1.0, Double(total) / clampedZoom))))
            let endOffset = min(total, max(windowLen, UInt64((Double(total) * clampedPos).rounded())))
            let startOffset = endOffset >= windowLen ? (endOffset - windowLen) : 0
            let w = try readWindow(channelID: ch.id, startOffset: startOffset, maxCount: Int(windowLen))
            built.append(CaptureSeries(channel: ch, first: w.first, samples: w.samples, stopped: w.stopped, error: w.error))
        }
        return CaptureSnapshot(created: created, captureID: captureID, automationTask: automationTask, series: built)
    }
}
