import Foundation

/// Runs one job at a time: whoever asks while it runs waits for that same run, and it is not started again.
@MainActor
public final class OneAtATime {
    private var current: Task<Void, Never>?

    public init() {}

    public func run(_ job: @escaping @MainActor () async -> Void) async {
        if let c = current { await c.value; return }
        let t = Task { await job() }
        current = t
        await t.value
        current = nil
    }
}
