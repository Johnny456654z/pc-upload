import BackgroundTasks
import Foundation

/// Uploads run by iOS itself, which carry on while the app is suspended.
final class BackgroundTransport: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    static let shared = BackgroundTransport()
    var wakeCompletion: (() -> Void)?

    private struct Pending {
        var continuation: CheckedContinuation<(Data, URLResponse), Error>
        var data = Data()
        var file: URL
    }
    private let lock = NSLock()
    private var pending: [Int: Pending] = [:]

    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.background(withIdentifier: "com.pcupload.background")
        config.isDiscretionary = false
        config.sessionSendsLaunchEvents = true
        config.timeoutIntervalForResource = 3600
        return URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }()

    func send(_ request: URLRequest, _ data: Data) async throws -> (Data, URLResponse) {
        // Background uploads must come from a file.
        let file = URL.temporaryDirectory.appending(path: "chunk-\(UUID().uuidString)")
        try data.write(to: file)
        let task = session.uploadTask(with: request, fromFile: file)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.withLock { pending[task.taskIdentifier] = Pending(continuation: continuation, file: file) }
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.withLock { pending[dataTask.taskIdentifier]?.data.append(data) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let item = lock.withLock({ pending.removeValue(forKey: task.taskIdentifier) }) else { return }
        try? FileManager.default.removeItem(at: item.file)
        if let error {
            item.continuation.resume(throwing: error)
        } else if let response = task.response {
            item.continuation.resume(returning: (item.data, response))
        } else {
            item.continuation.resume(throwing: URLError(.badServerResponse))
        }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        DispatchQueue.main.async {
            self.wakeCompletion?()
            self.wakeCompletion = nil
        }
    }
}

/// On iOS 26, asks the system to let a big upload finish after you leave the app, with its own progress display.
@MainActor
final class ContinuedUpload {
    private(set) var isRunning = false
    private var requested = false

    func begin(_ engine: UploadEngine) {
        guard #available(iOS 26.0, *), !requested, !isRunning, let batch = engine.current else { return }
        let permitted = Bundle.main.object(forInfoDictionaryKey: "BGTaskSchedulerPermittedIdentifiers") as? [String]
        guard let pattern = permitted?.first, pattern.hasSuffix("*") else { return }
        let id = pattern.dropLast() + UUID().uuidString
        let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: String(id), using: .main) { task in
            guard let task = task as? BGContinuedProcessingTask else { return }
            MainActor.assumeIsolated { self.follow(engine, task) }
        }
        guard registered else { return }
        let request = BGContinuedProcessingTaskRequest(
            identifier: String(id), title: "Sending to \(batch.folder.folderName)", subtitle: "\(engine.remaining) left")
        do {
            try BGTaskScheduler.shared.submit(request)
            requested = true
        } catch {
            // Not available here. The background session takes over instead.
        }
    }

    @available(iOS 26.0, *)
    private func follow(_ engine: UploadEngine, _ task: BGContinuedProcessingTask) {
        isRunning = true
        task.progress.totalUnitCount = 1000
        let watcher = Task {
            while engine.isWorking, !Task.isCancelled {
                if let batch = engine.current {
                    task.progress.completedUnitCount = Int64(engine.fraction(batch) * 1000)
                    task.updateTitle("Sending to \(batch.folder.folderName)", subtitle: "\(engine.remaining) left")
                }
                try? await Task.sleep(for: .seconds(1))
            }
            if isRunning { end(task, finished: engine.remaining == 0) }
        }
        task.expirationHandler = {
            Task { @MainActor in
                watcher.cancel()
                if self.isRunning { self.end(task, finished: false) }
            }
        }
    }

    @available(iOS 26.0, *)
    private func end(_ task: BGContinuedProcessingTask, finished: Bool) {
        isRunning = false
        requested = false
        if finished { task.progress.completedUnitCount = 1000 }
        task.setTaskCompleted(success: finished)
    }
}
