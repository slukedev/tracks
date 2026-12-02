import Foundation
import os
import Synchronization

/// Keeps the newest value of a record and writes it a moment later, off the caller's thread,
/// so a run of changes (every song of an album finishing, say) is one write, and the main
/// actor never encodes or touches the disk.
///
/// Only the newest value is ever written, and never before an older one: taking the value and
/// writing it happen under one lock. ``flush()`` writes what's waiting at once, for the moment
/// the app goes to the background or quits; ``PendingWrites/flushAll()`` does it for every writer.
public final class CoalescingWriter<Value: Sendable>: Sendable {
    private struct State {
        var pending: Value?
        var scheduled = false
    }

    private let delay: Duration
    private let write: @Sendable (Value) throws -> Void
    private let state = Mutex(State())
    private let writing = Mutex(())
    private static var log: Logger { Logger(subsystem: "com.luke.tracks", category: "CoalescingWriter") }

    /// - Parameters:
    ///   - delay: how long after the first change of a run the newest value is written.
    ///   - write: writes a value. Runs off the main actor, one call at a time.
    public init(delay: Duration = .seconds(1), write: @escaping @Sendable (Value) throws -> Void) {
        self.delay = delay
        self.write = write
        PendingWrites.register(self)
    }

    deinit {
        PendingWrites.unregister(self)
    }

    /// Keeps `value` to write: after `delay`, or sooner if flushed. A newer value kept before
    /// then replaces it.
    public func keep(_ value: Value) {
        let starts = state.withLock { state in
            state.pending = value
            defer { state.scheduled = true }
            return !state.scheduled
        }
        guard starts else { return }
        Task(priority: .utility) { [delay] in
            try? await Task.sleep(for: delay)
            self.flush()
        }
    }

    /// Whether a value is waiting to be written.
    public var hasPending: Bool {
        state.withLock { $0.pending != nil }
    }

    /// Writes the value waiting, if any, before returning. Safe from any thread.
    public func flush() {
        writing.withLock { _ in
            let value = state.withLock { state in
                state.scheduled = false
                return state.pending.take()
            }
            guard let value else { return }
            do {
                try write(value)
            } catch {
                Self.log.error("Couldn't write a record: \(error, privacy: .public)")
            }
        }
    }

    /// ``flush()``, off the caller's actor.
    @concurrent
    public func flushInBackground() async {
        flush()
    }
}

extension CoalescingWriter where Value: Encodable {
    /// Writes each value as JSON to `url`, replacing the file whole.
    public static func json(at url: URL, options: Data.WritingOptions = .atomic, delay: Duration = .seconds(1)) -> CoalescingWriter {
        CoalescingWriter(delay: delay) { value in
            let data = try JSONEncoder().encode(value)
            try data.write(to: url, options: options)
        }
    }
}

extension CoalescingWriter {
    /// Two records kept together and written as JSON in order: `first`, then `second`. Whatever
    /// ends the app between the two, `first` is never older than `second`.
    public static func json<First: Encodable & Sendable, Second: Encodable & Sendable>(
        at first: URL,
        then second: URL,
        delay: Duration = .zero
    ) -> CoalescingWriter where Value == (First, Second) {
        CoalescingWriter(delay: delay) { value in
            let encoder = JSONEncoder()
            try encoder.encode(value.0).write(to: first, options: .atomic)
            try encoder.encode(value.1).write(to: second, options: .atomic)
        }
    }
}

/// Every ``CoalescingWriter`` alive, to write what's waiting before the app can be suspended
/// or end.
public enum PendingWrites {
    private static let flushes = Mutex<[ObjectIdentifier: @Sendable () -> Void]>([:])

    static func register<Value>(_ writer: CoalescingWriter<Value>) {
        let id = ObjectIdentifier(writer)
        flushes.withLock { $0[id] = { [weak writer] in writer?.flush() } }
    }

    static func unregister<Value>(_ writer: CoalescingWriter<Value>) {
        let id = ObjectIdentifier(writer)
        _ = flushes.withLock { $0.removeValue(forKey: id) }
    }

    /// Writes what every writer has waiting, before returning.
    public static func flushAll() {
        let all = flushes.withLock { Array($0.values) }
        for flush in all { flush() }
    }

    /// ``flushAll()``, off the caller's actor.
    @concurrent
    public static func flushAllInBackground() async {
        flushAll()
    }
}
