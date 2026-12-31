import Foundation
@main struct Stabilization152Checks {
    static func main() {
        let a = UUID(), b = UUID(); var leases = WorkspaceLeases()
        precondition(leases.acquire(["a", "b"],task:a))
        precondition(!leases.acquire(["c", "b"],task:b) && leases.owners["c"] == nil)
        precondition(leases.acquire(["c"],task:b)); leases.release(a)
        precondition(leases.owners == ["c":b]); leases.release(b)
        precondition(leases.owners.isEmpty && !leases.acquire([],task:a))
        precondition(!leases.acquire((0..<129).map(String.init),task:a))
        for status in ["会话失效：未提交", "设备未就绪", "发送队列已满或消息过大"] { precondition(WorkspaceReceipt(device:"a",messageID:a,status:status,terminal:true).retryable) }
        for status in ["模拟器已接收", "应用重启：结果未知", "failed · 0/4 B", "cancelled · 0/4 B"] { precondition(!WorkspaceReceipt(device:"a",messageID:a,status:status,terminal:true).retryable) }
        precondition(!WorkspaceReceipt(device:"a",messageID:a,status:"设备未就绪",terminal:false).retryable)
        var gate = ServiceDiscoveryGate<String>(limit:3)
        precondition(gate.admit("root") && gate.admit("child") && !gate.admit("root"))
        precondition(gate.admit("same-uuid-other-instance") && !gate.admit("overflow"))
        let user = GATTNode(id:"d",parent:"c",uuid:"2901",kind:.descriptor)
        let cccd = GATTNode(id:"d",parent:"c",uuid:"2902",kind:.descriptor)
        precondition(GATTExplorerState.permitsDescriptorWrite(user,data:Data("description".utf8)))
        for data in [Data(),Data([0xff]),Data(repeating:65,count:65)] { precondition(!GATTExplorerState.permitsDescriptorWrite(user,data:data)) }
        precondition(!GATTExplorerState.permitsDescriptorWrite(cccd,data:Data([1,0])))
        precondition(AssignedBluetoothNumbers.name("2A08") == "Date Time")
        precondition(WorkspaceShortcut.sanitized("r") == "k" && WorkspaceShortcut.sanitized("j") == "j")
        var queue = MessageQueue(); let m1 = UUID(), m2 = UUID(), m3 = UUID()
        precondition(queue.enqueue(Data([1,2,3]),id:m1,task:a,now:0)); precondition(queue.enqueue(Data([4]),id:m2,task:a,now:0)); precondition(queue.enqueue(Data([5]),id:m3,task:b,now:0))
        precondition(queue.next(limit:1,now:0)?.id == m1); queue.cancel(task:a)
        precondition(queue.drainEvents().map(\.id) == [m2]); _ = queue.acknowledge(success:true)
        let events = queue.drainEvents(); precondition(events.count == 1 && events[0].id == m1 && events[0].sent == 1 && events[0].state == .cancelled)
        precondition(queue.next(limit:1,now:0)?.id == m3); _ = queue.acknowledge(success:true)
        precondition(queue.drainEvents().first?.state == .submitted && queue.isEmpty)
        print("PASS: atomic per-device leases, retry policy, descriptor whitelist, UUID lookup, shortcuts, in-flight cancellation and unrelated queue preservation")
    }
}
