/// Runs a detached unit of work while forwarding structured cancellation.
enum TaskSupport {
    static func runDetached<T: Sendable>(
        priority: TaskPriority = .utility,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        let task = Task.detached(priority: priority, operation: operation)
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    static func runDetached<T: Sendable>(
        priority: TaskPriority = .utility,
        operation: @escaping @Sendable () async -> T
    ) async -> T {
        let task = Task.detached(priority: priority, operation: operation)
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }
}
