import Foundation

/// Single-file HTTPS downloader with progress and cancellation.
final class APKDownloader: NSObject, URLSessionDownloadDelegate {
    private var session: URLSession?
    private var task: URLSessionDownloadTask?
    private var continuation: CheckedContinuation<URL, Error>?
    private var progressHandler: ((Int64, Int64) -> Void)?
    private var destinationDirectory: URL?
    private var fallbackFilename: String = "download.apk"
    private var finished = false

    /// Downloads `url` into `directory`, returning the final file URL.
    /// The filename is sanitized and never overwrites an existing file.
    func download(url: URL, to directory: URL,
                  progress: @escaping (Int64, Int64) -> Void) async throws -> URL {
        guard url.scheme?.lowercased() == "https" else { throw InstallCoreError.httpsRequired }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        destinationDirectory = directory
        fallbackFilename = APKValidator.sanitizedFilename(url.lastPathComponent)
        progressHandler = progress
        finished = false
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 60
        let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        self.session = session
        return try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            let task = session.downloadTask(with: url)
            self.task = task
            task.resume()
        }
    }

    func cancel() {
        task?.cancel()
    }

    private func finish(with result: Result<URL, Error>) {
        guard !finished else { return }
        finished = true
        session?.finishTasksAndInvalidate()
        session = nil
        task = nil
        let continuation = self.continuation
        self.continuation = nil
        continuation?.resume(with: result)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        if totalBytesWritten > APKValidator.maxBytes {
            downloadTask.cancel()
            finish(with: .failure(InstallCoreError.fileTooLarge))
            return
        }
        progressHandler?(totalBytesWritten, totalBytesExpectedToWrite)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        if let http = downloadTask.response as? HTTPURLResponse, http.statusCode != 200 {
            finish(with: .failure(InstallCoreError.httpStatus(http.statusCode)))
            return
        }
        guard let directory = destinationDirectory else {
            finish(with: .failure(InstallCoreError.invalidURL))
            return
        }
        let suggested = downloadTask.response?.suggestedFilename ?? fallbackFilename
        var name = APKValidator.sanitizedFilename(suggested)
        var destination = directory.appendingPathComponent(name)
        var counter = 1
        while FileManager.default.fileExists(atPath: destination.path) {
            let base = (name as NSString).deletingPathExtension
            name = "\(base)-\(counter).apk"
            destination = directory.appendingPathComponent(name)
            counter += 1
        }
        do {
            try FileManager.default.moveItem(at: location, to: destination)
            finish(with: .success(destination))
        } catch {
            finish(with: .failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
            finish(with: .failure(InstallCoreError.cancelled))
        } else {
            finish(with: .failure(error))
        }
    }
}
