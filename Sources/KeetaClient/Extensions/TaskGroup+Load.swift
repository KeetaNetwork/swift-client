import Foundation

internal extension TaskGroup {
    
    private struct IndexedResult<Result> {
        let index: Int
        let value: Result
    }
    
    /// Runs every task concurrently and collects all results.
    ///
    /// When `timeout` is set, the group stops waiting after that many seconds and returns only the
    /// tasks that finished in time, cancelling the rest — so one slow/hung task can't block the
    /// whole batch (e.g. a degraded anchor on one estimate candidate path). With `timeout == nil`
    /// (default) it waits for every task, exactly as before.
    static func load<IDs: Sequence>(
        _ ids: IDs,
        timeout: TimeInterval? = nil,
        task: @escaping (IDs.Element) async throws -> ChildTaskResult
    ) async throws -> [ChildTaskResult] {
        try await withThrowingTaskGroup(of: IndexedResult<ChildTaskResult>?.self) { group in
            var taskCount = 0
            for (index, id) in ids.enumerated() {
                group.addTask {
                    .init(index: index, value: try await task(id))
                }
                taskCount += 1
            }

            // Deadline task: yields a `nil` sentinel after `timeout` to break the collection loop.
            if let timeout {
                group.addTask {
                    try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                    return nil
                }
            }

            var results = [IndexedResult<ChildTaskResult>]()
            for try await result in group {
                guard let result else { break }          // timeout fired — return what finished
                results.append(result)
                if results.count == taskCount { break }  // all real tasks done — don't await the timer
            }
            group.cancelAll()

            return results
                .sorted(by: { $0.index < $1.index })
                .map { $0.value }
        }
    }

    /// Races each task and returns the first one that succeeds. Cancels the remaining tasks
    /// once a winner is found. If every task throws, the collected errors are surfaced via
    /// `AggregatedTaskError` so the caller can wrap them in a domain-specific error type.
    static func loadFirst<IDs: Sequence>(
        _ ids: IDs,
        task: @escaping (IDs.Element) async throws -> ChildTaskResult
    ) async throws -> ChildTaskResult {
        try await withThrowingTaskGroup(of: Result<ChildTaskResult, Error>.self) { group in
            for id in ids {
                group.addTask {
                    do { return .success(try await task(id)) }
                    catch { return .failure(error) }
                }
            }
            var errors: [Error] = []
            for try await result in group {
                switch result {
                case .success(let value):
                    group.cancelAll()
                    return value
                case .failure(let err):
                    errors.append(err)
                }
            }
            throw AggregatedTaskError(errors: errors)
        }
    }
}

internal struct AggregatedTaskError: Error {
    let errors: [Error]
}
