import Foundation

struct SourceDownload {
    let directory: URL

    private static let videoExtensions: Set<String> = [
        "avi", "flv", "m2ts", "m4v", "mkv", "mov", "mp4", "mpeg", "mpg", "mts", "ts", "webm", "wmv",
    ]
    private static let playlistExtensions: Set<String> = ["m3u", "m3u8", "mpd"]

    func save(_ source: URL, filename: String,
              shouldCancel: @escaping @Sendable () -> Bool,
              progress: @escaping @Sendable (Int64, Int64) -> Void) async throws -> String {
        guard !shouldCancel() else { throw URLError(.cancelled) }
        let invalidFile = PopcornError("This source doesn’t provide a direct video file.")
        guard !Self.playlistExtensions.contains(source.pathExtension.lowercased()) else { throw invalidFile }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 45
        config.timeoutIntervalForResource = 86_400
        return try await withCheckedThrowingContinuation { continuation in
            let observer = DownloadObserver(progress: progress, saveFile: { temporary, response in
                guard !shouldCancel() else { throw URLError(.cancelled) }
                return try finish(temporary, reply: response, filename: filename)
            }, complete: { continuation.resume(with: $0) })
            let session = URLSession(configuration: config, delegate: observer, delegateQueue: nil)
            let task = session.downloadTask(with: source)
            observer.checkCancellation(of: task, shouldCancel: shouldCancel)
            task.resume()
        }
    }

    private func finish(_ temporary: URL, reply: URLResponse?, filename: String) throws -> String {
        let invalidFile = PopcornError("This source doesn’t provide a direct video file.")
        let files = FileManager.default
        guard let reply = reply as? HTTPURLResponse, reply.statusCode == 200,
              let finalURL = reply.url, webURL(finalURL.absoluteString) != nil else {
            throw PopcornError("This link couldn’t be downloaded. Try refreshing the list.")
        }

        let mime = reply.mimeType?.lowercased() ?? ""
        let names = [reply.suggestedFilename, finalURL.lastPathComponent, filename].compactMap { $0 }
        guard !Self.playlistExtensions.contains(finalURL.pathExtension.lowercased()),
              !(reply.suggestedFilename.map { Self.playlistExtensions.contains(($0 as NSString).pathExtension.lowercased()) } ?? false),
              let sample = try videoSample(temporary) else { throw invalidFile }
        let container = videoContainer(sample)
        let knownContentType = mime.isEmpty || mime.hasPrefix("video/") || mime == "application/octet-stream"
        guard knownContentType || container != nil else { throw invalidFile }
        let name = names.lazy.compactMap(videoFilename).first
        let ext = name.map { ($0 as NSString).pathExtension }
            ?? container
            ?? ["video/mp4": "mp4", "video/x-matroska": "mkv", "video/webm": "webm",
                "video/quicktime": "mov", "video/mp2t": "ts"][mime]
        guard let ext else { throw invalidFile }
        let stem = name.map { ($0 as NSString).deletingPathExtension } ?? "Video"
        do {
            try files.createDirectory(at: directory, withIntermediateDirectories: true)
            for index in 1...10_000 {
                let suffix = index == 1 ? "" : " (\(index))"
                let destination = directory.appendingPathComponent("\(stem)\(suffix).\(ext)", isDirectory: false)
                do {
                    try files.moveItem(at: temporary, to: destination)
                    return destination.lastPathComponent
                } catch let error as CocoaError where error.code == .fileWriteFileExists {
                    continue
                }
            }
        } catch {
            throw PopcornError("Popped couldn’t save the file to Downloads.")
        }
        throw PopcornError("Popped couldn’t find an unused filename in Downloads.")
    }

    private func videoSample(_ file: URL) throws -> Data? {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        guard let data = try handle.read(upToCount: 1024), !data.isEmpty else { return nil }
        let text = String(decoding: data, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}")))
            .lowercased()
        return ["#extm3u", "<", "{", "[{", "[]"].contains { text.hasPrefix($0) } ? nil : data
    }

    private func videoContainer(_ sample: Data) -> String? {
        // File hosts can send a generic attachment MIME type for valid media.
        if sample.starts(with: [0x1A, 0x45, 0xDF, 0xA3]) {
            return sample.range(of: Data("webm".utf8)) == nil ? "mkv" : "webm"
        }
        if sample.count >= 12 {
            let box = String(decoding: sample[4..<8], as: UTF8.self)
            if box == "ftyp" { return "mp4" }
            if ["moov", "wide", "mdat"].contains(box) { return "mov" }
            if sample.starts(with: "RIFF".utf8), sample[8..<12].elementsEqual("AVI ".utf8) { return "avi" }
        }
        if sample.starts(with: "FLV".utf8) { return "flv" }
        if sample.starts(with: [0, 0, 1, 0xBA]) { return "mpg" }
        if sample.count > 376, sample[0] == 0x47, sample[188] == 0x47, sample[376] == 0x47 { return "ts" }
        return nil
    }

    private func videoFilename(_ value: String) -> String? {
        let last = (value.replacingOccurrences(of: "\\", with: "/") as NSString).lastPathComponent as NSString
        let ext = last.pathExtension.lowercased()
        guard Self.videoExtensions.contains(ext) else { return nil }
        let forbidden = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: ":"))
        let cleaned = last.deletingPathExtension.components(separatedBy: forbidden).joined(separator: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        let stem = String(decoding: cleaned.utf8.prefix(180), as: UTF8.self)
        return stem.isEmpty ? nil : "\(stem).\(ext)"
    }
}

private final class DownloadObserver: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let progress: @Sendable (Int64, Int64) -> Void
    private let saveFile: @Sendable (URL, URLResponse?) throws -> String
    private let complete: @Sendable (Result<String, Error>) -> Void
    // URLSession delivers these callbacks serially on its delegate queue.
    private var lastUpdate: TimeInterval = 0
    private var result: Result<String, Error>?
    private var cancellationTimer: DispatchSourceTimer?

    init(progress: @escaping @Sendable (Int64, Int64) -> Void,
         saveFile: @escaping @Sendable (URL, URLResponse?) throws -> String,
         complete: @escaping @Sendable (Result<String, Error>) -> Void) {
        self.progress = progress
        self.saveFile = saveFile
        self.complete = complete
    }

    func checkCancellation(of task: URLSessionDownloadTask, shouldCancel: @escaping @Sendable () -> Bool) {
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        timer.schedule(deadline: .now() + .milliseconds(150), repeating: .milliseconds(150),
                       leeway: .milliseconds(30))
        timer.setEventHandler { [weak task] in
            if shouldCancel() { task?.cancel() }
        }
        cancellationTimer = timer
        timer.resume()
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastUpdate >= 0.2 else { return }
        lastUpdate = now
        progress(totalBytesWritten, totalBytesExpectedToWrite)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        // URLSession removes this temporary file when the callback returns.
        result = Result { try saveFile(location, downloadTask.response) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        cancellationTimer?.cancel()
        session.finishTasksAndInvalidate()
        if let error {
            complete(.failure(error))
        } else {
            complete(result ?? .failure(PopcornError("Popped couldn’t save the file to Downloads.")))
        }
    }
}
