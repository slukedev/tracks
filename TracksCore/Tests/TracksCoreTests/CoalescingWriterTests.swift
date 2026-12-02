import Foundation
import Synchronization
import Testing
@testable import TracksCore

/// Serialized: ``PendingWrites/flushAll()`` reaches every writer alive, so one test flushing
/// all would cut short another's run of changes.
@Suite(.serialized)
struct CoalescingWriterTests {
    /// Records every value written, in order.
    final class Log: Sendable {
        private let values = Mutex<[Int]>([])
        var written: [Int] { values.withLock { $0 } }
        func append(_ value: Int) { values.withLock { $0.append(value) } }
    }

    @Test func `a run of changes is one write of the newest`() {
        let log = Log()
        let writer = CoalescingWriter<Int>(delay: .seconds(3600)) { log.append($0) }
        for value in 1...100 { writer.keep(value) }
        #expect(log.written.isEmpty)
        writer.flush()
        writer.flush()
        #expect(log.written == [100])
        #expect(!writer.hasPending)
    }

    @Test func `writes by itself after the delay`() async throws {
        let log = Log()
        let writer = CoalescingWriter<Int>(delay: .milliseconds(10)) { log.append($0) }
        writer.keep(1)
        writer.keep(2)
        let deadline = ContinuousClock.now + .seconds(10)
        while log.written.isEmpty, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(log.written == [2])
        // A change after that write starts a new run.
        writer.keep(3)
        while log.written.count < 2, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(log.written == [2, 3])
    }

    @Test func `never writes an older value after a newer one, and the last is never lost`() async {
        let log = Log()
        let writer = CoalescingWriter<Int>(delay: .zero) { log.append($0) }
        await withTaskGroup { group in
            group.addTask {
                for value in 1...2000 { writer.keep(value) }
            }
            for _ in 0..<4 {
                group.addTask {
                    for _ in 0..<500 { writer.flush() }
                }
            }
        }
        writer.flush()
        let written = log.written
        #expect(written.last == 2000)
        #expect(written == written.sorted())
        #expect(Set(written).count == written.count)
    }

    @Test func `flushing every writer writes what each has waiting`() {
        let first = Log()
        let second = Log()
        let a = CoalescingWriter<Int>(delay: .seconds(3600)) { first.append($0) }
        let b = CoalescingWriter<Int>(delay: .seconds(3600)) { second.append($0) }
        a.keep(1)
        b.keep(2)
        PendingWrites.flushAll()
        #expect(first.written == [1])
        #expect(second.written == [2])
    }

    @Test func `a failed write doesn't stop the next one`() {
        struct Full: Error {}
        let log = Log()
        let writer = CoalescingWriter<Int>(delay: .seconds(3600)) { value in
            if value == 1 { throw Full() }
            log.append(value)
        }
        writer.keep(1)
        writer.flush()
        writer.keep(2)
        writer.flush()
        #expect(log.written == [2])
    }

    @Test func `two records are written together, the first even when the second can't be`() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "CoalescingWriterTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let items = folder.appending(path: "downloads.json")
        let pending = folder.appending(path: "downloads-pending.json")
        let writer = CoalescingWriter<([String: Int], [String: Int])>.json(at: items, then: pending, delay: .seconds(3600))

        writer.keep((["song": 1], [:]))
        writer.flush()
        #expect(try JSONDecoder().decode([String: Int].self, from: Data(contentsOf: items)) == ["song": 1])
        #expect(try JSONDecoder().decode([String: Int].self, from: Data(contentsOf: pending)) == [:])

        // The pending record can't be written (a folder stands in its place): the songs still are.
        try FileManager.default.removeItem(at: pending)
        try FileManager.default.createDirectory(at: pending, withIntermediateDirectories: true)
        writer.keep((["song": 1, "next": 2], [:]))
        writer.flush()
        #expect(try JSONDecoder().decode([String: Int].self, from: Data(contentsOf: items)) == ["song": 1, "next": 2])
    }

    @Test func `writes JSON to its file, replacing it whole`() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "CoalescingWriterTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "record.json")
        let writer = CoalescingWriter<[String: Int]>.json(at: url, delay: .seconds(3600))
        writer.keep(["a": 1, "b": 2])
        writer.keep(["a": 3])
        writer.flush()
        let read = try JSONDecoder().decode([String: Int].self, from: Data(contentsOf: url))
        #expect(read == ["a": 3])
    }
}
