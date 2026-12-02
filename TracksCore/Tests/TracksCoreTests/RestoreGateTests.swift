import Testing
@testable import TracksCore

@MainActor
struct RestoreGateTests {
    @Test func `open from the start, so nothing waits`() async {
        let gate = RestoreGate()
        #expect(gate.isOpen)
        await gate.wait()
    }

    @Test func `what waits for a read goes on, in order, once it opens`() async {
        let gate = RestoreGate()
        gate.close()
        var order: [Int] = []
        let first = Task { await gate.wait(); order.append(1) }
        let second = Task { await gate.wait(); order.append(2) }
        await Task.yield()
        await Task.yield()
        #expect(order.isEmpty)
        #expect(!gate.isOpen)
        gate.open()
        await first.value
        await second.value
        #expect(order == [1, 2])
    }
}
