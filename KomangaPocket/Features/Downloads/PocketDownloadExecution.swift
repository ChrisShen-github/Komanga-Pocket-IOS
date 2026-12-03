@preconcurrency import BackgroundTasks
import UIKit

@MainActor
final class PocketDownloadExecution: PocketDownloadExecuting {
    static let shared = PocketDownloadExecution()

    private struct Work {
        let id: UUID
        let totalPages: Int
        let onExpiration: @MainActor () -> Void
        var completedPages: Int
        var shortAssertion: UIBackgroundTaskIdentifier = .invalid
        var requestIdentifier: String?
        var continuedTask: BGTask?
    }

    private static let title = String(localized: "正在下载漫画")
    private var work: Work?

    private init() {}

    func begin(
        totalPages: Int,
        completedPages: Int,
        allowsContinuedProcessing: Bool,
        onExpiration: @escaping @MainActor () -> Void
    ) -> UUID {
        if let work { finish(work.id, success: false) }
        let id = UUID()
        work = Work(id: id, totalPages: totalPages, onExpiration: onExpiration, completedPages: completedPages)

        let assertion = UIApplication.shared.beginBackgroundTask(withName: "Save manga download page") { [weak self] in
            self?.expireAssertion(id)
        }
        work?.shortAssertion = assertion

        if #available(iOS 26.0, *), allowsContinuedProcessing, UIApplication.shared.applicationState == .active {
            submitContinuedTask(id: id, completedPages: completedPages, totalPages: totalPages)
        }
        return id
    }

    func update(_ id: UUID, completedPages: Int) {
        guard work?.id == id else { return }
        work?.completedPages = completedPages
        if #available(iOS 26.0, *), let task = work?.continuedTask as? BGContinuedProcessingTask, let work {
            reportProgress(task, work: work)
        } else if let work, UIApplication.shared.applicationState == .background,
                  work.requestIdentifier == nil, completedPages < work.totalPages {
            // UIKit's short assertion is for preserving the current page, not downloading another one.
            expire(id)
        }
    }

    func finish(_ id: UUID, success: Bool) {
        guard let work, work.id == id else { return }
        self.work = nil
        endAssertion(work.shortAssertion)
        if let continuedTask = work.continuedTask {
            continuedTask.expirationHandler = nil
            continuedTask.setTaskCompleted(success: success)
        } else if let identifier = work.requestIdentifier {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
        }
    }

    private func expireAssertion(_ id: UUID) {
        guard let work, work.id == id else { return }
        self.work?.shortAssertion = .invalid
        endAssertion(work.shortAssertion)
        if work.continuedTask == nil, UIApplication.shared.applicationState == .background {
            expire(id)
        }
    }

    private func endAssertion(_ assertion: UIBackgroundTaskIdentifier) {
        if assertion != .invalid { UIApplication.shared.endBackgroundTask(assertion) }
    }

    private func expire(_ id: UUID) {
        guard let work, work.id == id else { return }
        finish(id, success: false)
        work.onExpiration()
    }

    @available(iOS 26.0, *)
    private func submitContinuedTask(id: UUID, completedPages: Int, totalPages: Int) {
        guard let bundleID = Bundle.main.bundleIdentifier else { return }
        let identifier = "\(bundleID).download.\(id.uuidString)"
        let scheduler = BGTaskScheduler.shared
        let registered = scheduler.register(forTaskWithIdentifier: identifier, using: .main) { [weak self] task in
            MainActor.assumeIsolated {
                guard let self, let task = task as? BGContinuedProcessingTask else {
                    task.setTaskCompleted(success: false)
                    return
                }
                self.attachContinuedTask(task, id: id)
            }
        }
        guard registered else { return }
        let request = BGContinuedProcessingTaskRequest(
            identifier: identifier,
            title: Self.title,
            subtitle: subtitle(completedPages: completedPages, totalPages: totalPages)
        )
        request.strategy = .fail
        do {
            try scheduler.submit(request)
            work?.requestIdentifier = identifier
        } catch {
            // Foreground transfer and the short file-saving assertion remain available.
        }
    }

    @available(iOS 26.0, *)
    private func attachContinuedTask(_ task: BGContinuedProcessingTask, id: UUID) {
        guard let work, work.id == id else {
            task.setTaskCompleted(success: false)
            return
        }
        self.work?.continuedTask = task
        self.work?.shortAssertion = .invalid
        endAssertion(work.shortAssertion)
        task.expirationHandler = { [weak self] in
            Task { @MainActor in self?.expire(id) }
        }
        reportProgress(task, work: work)
    }

    @available(iOS 26.0, *)
    private func reportProgress(_ task: BGContinuedProcessingTask, work: Work) {
        task.progress.totalUnitCount = Int64(work.totalPages)
        task.progress.completedUnitCount = Int64(work.completedPages)
        task.updateTitle(Self.title, subtitle: subtitle(completedPages: work.completedPages, totalPages: work.totalPages))
    }

    private func subtitle(completedPages: Int, totalPages: Int) -> String {
        String(localized: "\(completedPages) / \(totalPages) 页")
    }
}
