/// Holds back what must not happen before something saved has been read back: a save that
/// would write over it, or a command that would act without it. Open from the start unless
/// closed for a read; everything waiting goes on as it opens.
@MainActor
public final class RestoreGate {
    public private(set) var isOpen = true
    private var waiting: [CheckedContinuation<Void, Never>] = []

    public init() {}

    /// For the moment a read starts.
    public func close() {
        isOpen = false
    }

    public func open() {
        isOpen = true
        let resumed = waiting
        waiting = []
        for continuation in resumed { continuation.resume() }
    }

    /// Returns at once when open, or when it next opens.
    public func wait() async {
        guard !isOpen else { return }
        await withCheckedContinuation { waiting.append($0) }
    }
}
