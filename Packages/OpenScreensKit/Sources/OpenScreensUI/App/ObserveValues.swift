import Observation

/// Reads the initial value and then the latest value after each change.
@MainActor
func observeValues<Value>(
    _ read: @MainActor () -> Value,
    onValue: @MainActor (Value) async -> Void
) async {
    let (changes, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    defer { continuation.finish() }
    continuation.yield(())
    for await _ in changes {
        guard !Task.isCancelled else { return }
        // Observation fires before the write. Queue a fresh read on the main
        // actor so it sees the committed value and tracks the next change.
        let value = withObservationTracking(read) {
            continuation.yield(())
        }
        await onValue(value)
    }
}
