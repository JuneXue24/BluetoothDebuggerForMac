import Foundation

// One worker and one coalesced snapshot per recording. No unbounded disk queue.
final class CaptureRecorder {
    private static let diskQueue=DispatchQueue(label:"BlueGlass.capture.disk",qos:.utility)
    private let archive:CaptureArchive;private let lock=NSLock();private var pending:CaptureSnapshot?;private var busy=false;private var failed=false;private var segmenter=CaptureSegmenter()
    private var status="等待采样"
    init(archive:CaptureArchive){self.archive=archive}
    var isBusy:Bool{lock.lock();defer{lock.unlock()};return busy}
    var hasFailed:Bool{lock.lock();defer{lock.unlock()};return failed}
    var state:String{lock.lock();defer{lock.unlock()};return status}
    func offer(_ snapshot:CaptureSnapshot){lock.lock();guard !failed else{lock.unlock();return};pending=snapshot;if busy{lock.unlock();return};busy=true;lock.unlock();Self.diskQueue.async{[self] in drain()}}
    private func drain(){while true{lock.lock();guard let snapshot=pending,!failed else{busy=false;pending=nil;lock.unlock();return};pending=nil;lock.unlock()
        do {if let segment=segmenter.delta(snapshot){try archive.save(segment)};lock.lock();status="记录中/已落盘 · 缓冲覆盖丢失 \(segmenter.overwritten) 个已解码样本";lock.unlock()}
        catch {lock.lock();failed=true;status="记录失败：\(error.localizedDescription)";lock.unlock()}
    }}
}
