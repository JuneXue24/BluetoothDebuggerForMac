import Foundation
import CoreBluetooth
import IOBluetooth

// MARK: - BLE & SPP TransportAdapter Implementations (Unified Architecture)

protocol BLEWriteLink: AnyObject {
    var canSendWithoutResponse: Bool { get }
    func maxWriteLength(withResponse: Bool) -> Int
    func writeBytes(_ data: Data, withResponse: Bool)
}

final class CoreBluetoothWriteLink: BLEWriteLink {
    private weak var peripheral: CBPeripheral?
    private weak var characteristic: CBCharacteristic?
    init(peripheral: CBPeripheral, characteristic: CBCharacteristic) {
        self.peripheral = peripheral
        self.characteristic = characteristic
    }
    var canSendWithoutResponse: Bool { peripheral?.canSendWriteWithoutResponse ?? false }
    func maxWriteLength(withResponse: Bool) -> Int {
        guard let peripheral else { return 20 }
        return max(1, peripheral.maximumWriteValueLength(for: withResponse ? .withResponse : .withoutResponse))
    }
    func writeBytes(_ data: Data, withResponse: Bool) {
        guard let peripheral, let characteristic else { return }
        peripheral.writeValue(data, for: characteristic, type: withResponse ? .withResponse : .withoutResponse)
    }
}

/// Unified TransportAdapter wrapping a configured BLE UART channel.
/// GATT Explorer direct operations and discovery stay isolated at the session gate.
final class BLEUARTTransportAdapter: TransportAdapter {
    var onReady: (() -> Void)?
    var onData: ((Data) -> Void)?
    var onClosed: ((String) -> Void)?
    var onStatus: ((String) -> Void)?
    var onFlowControlReady: (() -> Void)?

    private let link: BLEWriteLink
    let usesAck: Bool
    private var closed = false
    private var ready = false
    private var inFlightCompletion: ((Bool, String) -> Void)?

    init(link: BLEWriteLink, usesAck: Bool) {
        self.link = link
        self.usesAck = usesAck
    }

    var adapterKind: String { "BLE" }
    var maxWriteLength: Int { link.maxWriteLength(withResponse: usesAck) }
    var canSendNow: Bool { !closed && ready && (usesAck ? inFlightCompletion == nil : link.canSendWithoutResponse) }
    var hasInFlightWrite: Bool { inFlightCompletion != nil }

    func start() {
        guard !closed, !ready else { return }
        ready = true
        onStatus?(usesAck ? "BLE 透传就绪 (Write with response)" : "BLE 透传就绪 (Write without response)")
        onReady?()
    }

    func send(_ data: Data, completion: @escaping (Bool, String) -> Void) {
        guard !closed, ready, !data.isEmpty else {
            completion(false, "BLE 透传未就绪")
            return
        }
        guard data.count <= maxWriteLength else {
            completion(false, "单次写入超出 BLE MTU 上限 (\(maxWriteLength) B)")
            return
        }
        if usesAck {
            guard inFlightCompletion == nil else {
                completion(false, "BLE 有响应写入忙")
                return
            }
            inFlightCompletion = completion
            link.writeBytes(data, withResponse: true)
        } else {
            guard link.canSendWithoutResponse else {
                completion(false, "BLE 系统无响应写入流控繁忙")
                return
            }
            link.writeBytes(data, withResponse: false)
            completion(true, "已提交系统（无响应写入，非设备确认）")
        }
    }

    func handleWriteComplete(error: String?) {
        guard !closed, let cb = inFlightCompletion else { return }
        inFlightCompletion = nil
        if let error {
            cb(false, "写入失败: " + error)
        } else {
            cb(true, "GATT 写入回调确认（非业务确认）")
        }
    }

    func handleNotification(_ data: Data) {
        guard !closed, ready, !data.isEmpty else { return }
        onData?(data)
    }

    func handleReadyToSendWithoutResponse() {
        guard !closed, ready else { return }
        onFlowControlReady?()
    }

    func close() {
        terminate("BLE 透传通道已关闭")
    }

    func terminate(_ reason: String) {
        guard !closed else { return }
        closed = true
        ready = false
        let pending = inFlightCompletion
        inFlightCompletion = nil
        pending?(false, reason)
        onClosed?(reason)
    }
}

// MARK: - Classic SPP RFCOMM TransportAdapter

protocol RFCOMMChannelLink: AnyObject {
    var isChannelOpen: Bool { get }
    var channelMTU: Int { get }
    func writeAsyncBytes(_ pointer: UnsafeMutableRawPointer, length: UInt16, refcon: UnsafeMutableRawPointer) -> IOReturn
    func closeChannel()
}

final class IOBluetoothRFCOMMLink: RFCOMMChannelLink {
    let channel: IOBluetoothRFCOMMChannel
    init(_ channel: IOBluetoothRFCOMMChannel) { self.channel = channel }
    var isChannelOpen: Bool { channel.isOpen() }
    var channelMTU: Int { max(1, Int(channel.getMTU())) }
    func writeAsyncBytes(_ pointer: UnsafeMutableRawPointer, length: UInt16, refcon: UnsafeMutableRawPointer) -> IOReturn {
        channel.writeAsync(pointer, length: length, refcon: refcon)
    }
    func closeChannel() { _ = channel.close() }
}

/// Unified TransportAdapter wrapping a Classic Bluetooth SPP RFCOMM channel.
/// Retains async write buffers safely until matching refcon completion or channel closure.
final class SPPRFCOMMTransportAdapter: TransportAdapter {
    private final class OwnedBuffer {
        let pointer: UnsafeMutableRawPointer
        let count: Int
        let token: UnsafeMutableRawPointer
        init(_ data: Data, token: UnsafeMutableRawPointer) {
            self.token = token
            self.count = data.count
            self.pointer = .allocate(byteCount: max(1, count), alignment: 1)
            data.copyBytes(to: pointer.assumingMemoryBound(to: UInt8.self), count: count)
        }
        deinit { pointer.deallocate() }
    }

    var onReady: (() -> Void)?
    var onData: ((Data) -> Void)?
    var onClosed: ((String) -> Void)?
    var onStatus: ((String) -> Void)?

    private let link: RFCOMMChannelLink
    private var closed = false
    private var ready = false
    private var tokenCounter: UInt = 0
    private var activeBuffer: OwnedBuffer?
    private var activeCompletion: ((Bool, String) -> Void)?

    init(link: RFCOMMChannelLink) {
        self.link = link
    }

    var adapterKind: String { "SPP" }
    var maxWriteLength: Int { link.channelMTU }
    var canSendNow: Bool { !closed && ready && link.isChannelOpen && activeBuffer == nil }
    var hasInFlightBuffer: Bool { activeBuffer != nil }

    func start() {
        guard !closed else { return }
        guard link.isChannelOpen else {
            terminate("SPP 通道未打开")
            return
        }
        ready = true
        onStatus?("SPP RFCOMM 就绪 (MTU \(maxWriteLength) B)")
        onReady?()
    }

    func send(_ data: Data, completion: @escaping (Bool, String) -> Void) {
        guard !closed, ready, link.isChannelOpen, !data.isEmpty else {
            completion(false, "SPP 通道未就绪或已断开")
            return
        }
        guard activeBuffer == nil else {
            completion(false, "SPP 异步写入忙")
            return
        }
        let mtu = maxWriteLength
        guard data.count <= mtu, data.count <= Int(UInt16.max) else {
            completion(false, "SPP 写入超出 RFCOMM MTU (\(mtu) B)")
            return
        }
        tokenCounter &+= 1
        if tokenCounter == 0 { tokenCounter = 1 }
        let token = UnsafeMutableRawPointer(bitPattern: tokenCounter)!
        let buffer = OwnedBuffer(data, token: token)
        activeBuffer = buffer
        activeCompletion = completion
        let status = link.writeAsyncBytes(buffer.pointer, length: UInt16(buffer.count), refcon: token)
        if status != kIOReturnSuccess {
            activeBuffer = nil
            activeCompletion = nil
            completion(false, "SPP 写入失败 \(status)")
        }
    }

    func handleWriteComplete(refcon: UnsafeMutableRawPointer?, status: IOReturn, bytesWritten: Int?) {
        guard !closed, let buffer = activeBuffer, buffer.token == refcon else { return }
        let cb = activeCompletion
        activeBuffer = nil
        activeCompletion = nil
        let ok = status == kIOReturnSuccess && (bytesWritten == nil || bytesWritten == buffer.count)
        let reason = ok ? "SPP 异步写入完成（非业务确认）" : "SPP 回调失败或短写: \(status)"
        cb?(ok, reason)
    }

    func handleIncomingData(_ data: Data) {
        guard !closed, ready, !data.isEmpty else { return }
        onData?(data)
    }

    func handleChannelClosed(reason: String = "SPP 已断开") {
        terminate(reason)
    }

    func close() {
        let shouldClose = !closed
        terminate("SPP 通道已关闭")
        if shouldClose {
            link.closeChannel()
        }
    }

    private func terminate(_ reason: String) {
        guard !closed else { return }
        closed = true
        ready = false
        let cb = activeCompletion
        activeCompletion = nil
        activeBuffer = nil
        cb?(false, reason)
        onClosed?(reason)
    }
}

// MARK: - USB Serial Hotplug Diff Monitor

struct SerialHotplugDelta: Equatable {
    let added: [String]
    let removed: [String]
    let current: [String]
    var changed: Bool { !added.isEmpty || !removed.isEmpty }
}

struct SerialPortMonitor {
    private(set) var knownPorts: [String] = []
    mutating func update(ports: [String]) -> SerialHotplugDelta {
        let normalized = Array(Set(ports)).sorted()
        let oldSet = Set(knownPorts)
        let newSet = Set(normalized)
        let added = newSet.subtracting(oldSet).sorted()
        let removed = oldSet.subtracting(newSet).sorted()
        knownPorts = normalized
        return SerialHotplugDelta(added: added, removed: removed, current: normalized)
    }
}
