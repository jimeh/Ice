//
//  TemporaryExposureScheduler.swift
//  Ice
//

import Foundation

/// Schedules temporary-exposure timers and serializes rehide worker execution.
@MainActor
final class TemporaryExposureScheduler {
    /// Timer identifiers used by the scheduler.
    enum TimerID: Hashable {
        case rehide
        case immediateRetry
        case forcedSnapshotRefresh
    }

    /// Pending scheduled timer tasks.
    private var timerTasks = [TimerID: Task<Void, Never>]()

    /// Tokens used to avoid older canceled tasks clearing newer timers.
    private var timerTokens = [TimerID: UUID]()

    /// Currently running rehide worker task.
    private var rehideWorkerTask: Task<Void, Never>?

    /// Returns whether a rehide worker is currently running.
    var isRehideWorkerActive: Bool {
        rehideWorkerTask != nil
    }

    /// Schedules a one-shot timer task, replacing any pending task with the same id.
    func scheduleTimer(
        _ id: TimerID,
        after delay: Duration,
        operation: @escaping @MainActor () async -> Void
    ) {
        cancelTimer(id)
        let token = UUID()
        timerTokens[id] = token
        timerTasks[id] = Task { @MainActor [weak self] in
            defer {
                if let self, self.timerTokens[id] == token {
                    self.timerTasks[id] = nil
                    self.timerTokens[id] = nil
                }
            }
            do {
                try await Task.sleep(for: delay)
            } catch {
                return
            }
            await operation()
        }
    }

    /// Cancels a scheduled timer task.
    func cancelTimer(_ id: TimerID) {
        timerTasks[id]?.cancel()
        timerTasks[id] = nil
        timerTokens[id] = nil
    }

    /// Runs a serialized rehide worker if one is not already active.
    ///
    /// - Returns: `true` if the worker was started, `false` if one was already running.
    @discardableResult
    func runRehideWorker(
        _ operation: @escaping @MainActor () async -> Void
    ) -> Bool {
        guard rehideWorkerTask == nil else {
            return false
        }

        rehideWorkerTask = Task { @MainActor [weak self] in
            defer {
                self?.rehideWorkerTask = nil
            }
            await operation()
        }
        return true
    }
}
