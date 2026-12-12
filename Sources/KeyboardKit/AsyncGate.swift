/// A FIFO permit for transactions that span actor suspension points.
package actor AsyncGate {
    private var held = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    package init() {}

    package func enter() async {
        if !held {
            held = true
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    package func leave() {
        if waiters.isEmpty {
            held = false
        } else {
            waiters.removeFirst().resume()
        }
    }

    package nonisolated func perform<T: Sendable>(
        _ operation: @Sendable () async throws -> T
    ) async throws -> T {
        await enter()
        do {
            try Task.checkCancellation()
            let result = try await operation()
            await leave()
            return result
        } catch {
            await leave()
            throw error
        }
    }
}
