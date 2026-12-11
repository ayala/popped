import Darwin
import Foundation
import JavaScriptCore

struct NuvioRepository: Decodable {
    struct Provider: Decodable {
        let id: String
        let name: String
        let filename: String
        let supportedTypes: [String]
        let enabled: Bool?
    }

    let scrapers: [Provider]

    static let sampleURL = "https://interactive-examples.mdn.mozilla.net/media/cc0-videos/flower.mp4"

    struct WorkerInput: Codable {
        let script: String
        let id: String
        let type: String
        let season: Int?
        let episode: Int?
        let allowedHosts: Set<String>
        let testOrigin: URL?
        var realDebridKey: String? = nil
    }

    static func streams(settings: Settings, media: Media, episode: Episode?, tmdbID: Int?) async throws -> [Stream] {
        let type = media.type == .series ? "tv" : "movie"
        let testOrigin = settings.catalogBase.host == "127.0.0.1" ? settings.catalogBase : nil
        let repositoryURL: URL
        if settings.nuvioRepository == "sample" {
            repositoryURL = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
                .appendingPathComponent("Popped.alfredui/NuvioDemo/manifest.json")
        } else {
            guard let remote = webURL(settings.nuvioRepository),
                  NuvioHTTP.permits(remote, hosts: [remote.host?.lowercased() ?? ""], testOrigin: testOrigin) else {
                throw PopcornError("Enter an HTTPS Nuvio repository manifest URL in Configure Workflow.")
            }
            repositoryURL = remote
        }
        let hosts = Set([repositoryURL.host?.lowercased() ?? ""] + settings.nuvioHosts)
        let manifest = try await resource(repositoryURL, hosts: hosts, testOrigin: testOrigin)
        guard let repository = try? JSONDecoder().decode(Self.self, from: manifest) else {
            throw PopcornError("This URL didn’t return a Nuvio plugin repository.")
        }
        let requested = settings.nuvioProviderIDs
        let applicable = repository.scrapers.filter { provider in
            provider.supportedTypes.contains(type) &&
                (requested.isEmpty ? provider.enabled != false : requested.contains(provider.id))
        }
        let providers = requested.isEmpty ? Array(applicable.prefix(1)) : applicable
        guard !providers.isEmpty else {
            if !requested.isEmpty && !repository.scrapers.contains(where: { requested.contains($0.id) }) {
                throw PopcornError("Those provider IDs weren’t found in the Nuvio repository.")
            }
            return []
        }
        let id = tmdbID.map(String.init) ?? media.id
        return try await withThrowingTaskGroup(of: (Int, Result<[Stream], Error>).self) { group in
            var pending = providers.enumerated().makeIterator()
            func start(_ index: Int, _ provider: Provider) {
                group.addTask {
                    let result: Result<[Stream], Error>
                    do {
                        guard let url = URL(string: provider.filename, relativeTo: repositoryURL)?.absoluteURL,
                              url.pathExtension.lowercased() == "js",
                              url.isFileURL == repositoryURL.isFileURL else {
                            throw PopcornError("A Nuvio provider has an invalid script URL.")
                        }
                        if url.isFileURL {
                            let folder = repositoryURL.deletingLastPathComponent().resolvingSymlinksInPath().path + "/"
                            guard url.resolvingSymlinksInPath().path.hasPrefix(folder) else {
                                throw PopcornError("The bundled Nuvio provider path is invalid.")
                            }
                        }
                        let data = try await resource(url, hosts: hosts, testOrigin: testOrigin)
                        guard let js = String(data: data, encoding: .utf8) else {
                            throw PopcornError("A Nuvio provider returned an unreadable script.")
                        }
                        let torrentio = provider.id == "torrentio" && NuvioTorrentio.matches(repositoryURL, script: url)
                        let input = WorkerInput(script: js, id: id, type: type, season: episode?.season,
                                                episode: episode?.number,
                                                allowedHosts: torrentio ? hosts.union(NuvioTorrentio.hosts) : hosts,
                                                testOrigin: testOrigin,
                                                realDebridKey: torrentio ? settings.nuvioRealDebridKey.nonEmpty : nil)
                        let streams = try await Task.detached { try NuvioWorker.run(input) }.value
                        let label = "Nuvio · " + provider.name
                        result = .success(streams.compactMap { stream in
                            guard let link = stream.url, link.contains(NuvioTorrentio.keyPlaceholder) else {
                                return stream.from(label)
                            }
                            guard let key = input.realDebridKey,
                                  let playback = NuvioTorrentio.playbackURL(link, key: key) else { return nil }
                            return stream.from(label, playbackURL: playback.absoluteString)
                        })
                    } catch {
                        result = .failure(error)
                    }
                    return (index, result)
                }
            }
            for _ in 0..<min(4, providers.count) {
                if let (index, provider) = pending.next() { start(index, provider) }
            }
            var successes: [(Int, [Stream])] = []
            var firstError: Error?
            while let (index, result) = try await group.next() {
                if let (nextIndex, provider) = pending.next() { start(nextIndex, provider) }
                switch result {
                case .success(let streams): successes.append((index, streams))
                case .failure(let error): if firstError == nil { firstError = error }
                }
            }
            if successes.isEmpty, let firstError { throw firstError }
            return successes.sorted { $0.0 < $1.0 }.flatMap { $0.1 }
        }
    }

    private static func resource(_ url: URL, hosts: Set<String>, testOrigin: URL?) async throws -> Data {
        if url.isFileURL { return try Data(contentsOf: url) }
        let (data, response) = try await NuvioHTTP.load(URLRequest(url: url), hosts: hosts, testOrigin: testOrigin)
        guard (200..<300).contains(response.statusCode) else {
            throw PopcornError("The Nuvio repository returned HTTP \(response.statusCode).")
        }
        return data
    }
}

enum NuvioTorrentio {
    static let host = "torrentio.strem.fun"
    static let hosts: Set<String> = [host, "api.themoviedb.org"]
    static let keyPlaceholder = "popped-nuvio-token-placeholder"

    private static func validKey(_ key: String) -> Bool {
        key.utf8.count <= 512 && key.range(of: #"^[a-zA-Z0-9_-]+$"#, options: .regularExpression) != nil
    }

    static func matches(_ repository: URL, script: URL) -> Bool {
        ["main", "refs/heads/main"].contains { ref in
            let root = "https://raw.githubusercontent.com/NuvioPlugin/All-in-One-Nuvio/\(ref)"
            return repository.absoluteString == root + "/manifest.json"
                && script.absoluteString == root + "/providers/torrentio.js"
        }
    }

    static func authenticatedURL(_ url: URL, key: String) -> URL? {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme == "https", parts.host == host, parts.port == nil,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              validKey(key) else { return nil }
        let prefix = "/realdebrid=" + keyPlaceholder
        let path = parts.percentEncodedPath
        guard path.hasPrefix(prefix) else { return nil }
        let streamPath = String(path.dropFirst(prefix.count))
        guard streamPath.range(of: #"^/stream/(movie/tt[0-9]+|series/tt[0-9]+:[0-9]+:[0-9]+)\.json$"#,
                               options: .regularExpression) != nil else { return nil }
        parts.percentEncodedPath = "/realdebrid=" + key + streamPath
        return parts.url
    }

    // Torrentio echoes the key in its resolver URLs. Restore it only after the script returns.
    static func playbackURL(_ url: String, key: String) -> URL? {
        guard var parts = URLComponents(string: url),
              parts.scheme == "https", parts.host == host, parts.port == nil,
              parts.user == nil, parts.password == nil,
              parts.query == nil, parts.fragment == nil,
              validKey(key) else { return nil }
        let prefix = "/resolve/realdebrid/" + keyPlaceholder + "/"
        guard parts.percentEncodedPath.hasPrefix(prefix) else { return nil }
        let resource = parts.percentEncodedPath.dropFirst(prefix.count)
        let segments = resource.split(separator: "/", omittingEmptySubsequences: false)
        guard segments.count == 4,
              segments[0].range(of: #"^[a-fA-F0-9]{40}$"#, options: .regularExpression) != nil,
              segments[1].range(of: #"^[a-zA-Z0-9_-]+$"#, options: .regularExpression) != nil,
              segments[2].range(of: #"^[0-9]+$"#, options: .regularExpression) != nil,
              let filename = segments[3].removingPercentEncoding, !filename.isEmpty,
              filename != ".", filename != "..", !filename.contains(keyPlaceholder),
              !filename.contains("/"), !filename.contains("\\")
        else { return nil }
        parts.percentEncodedPath = "/resolve/realdebrid/" + key + "/" + resource
        return parts.url
    }
}

private final class NuvioHTTP: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let hosts: Set<String>
    let testOrigin: URL?
    let allowRedirects: Bool

    init(hosts: Set<String>, testOrigin: URL?, allowRedirects: Bool) {
        self.hosts = hosts
        self.testOrigin = testOrigin
        self.allowRedirects = allowRedirects
    }

    static func permits(_ url: URL, hosts: Set<String>, testOrigin: URL?) -> Bool {
        guard let value = webURL(url.absoluteString), let host = value.host?.lowercased(),
              hosts.contains(host) else { return false }
        if host == "127.0.0.1" {
            return testOrigin?.host == host && testOrigin?.port == value.port && value.scheme == "http"
        }
        return value.scheme == "https" && host.contains(".") && !host.hasSuffix(".local")
            && host.rangeOfCharacter(from: CharacterSet.letters) != nil
    }

    static func load(_ request: URLRequest, hosts: Set<String>, testOrigin: URL?,
                     allowRedirects: Bool = true) async throws -> (Data, HTTPURLResponse) {
        guard let url = request.url, permits(url, hosts: hosts, testOrigin: testOrigin) else {
            throw PopcornError("A Nuvio provider requested a host outside its configured HTTPS hosts.")
        }
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 3
        config.timeoutIntervalForResource = 4
        let delegate = NuvioHTTP(hosts: hosts, testOrigin: testOrigin, allowRedirects: allowRedirects)
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(for: request)
        guard let response = response as? HTTPURLResponse else {
            throw PopcornError("The Nuvio provider returned an invalid HTTP response.")
        }
        let limit = 2_097_152
        guard response.expectedContentLength <= limit else {
            throw PopcornError("The Nuvio provider response is too large.")
        }
        var data = Data()
        for try await byte in bytes {
            guard data.count < limit else { throw PopcornError("The Nuvio provider response is too large.") }
            data.append(byte)
        }
        return (data, response)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard allowRedirects, let url = request.url, Self.permits(url, hosts: hosts, testOrigin: testOrigin) else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }
}

enum NuvioWorker {
    static let command = "nuvio-worker"

    static func run(_ input: NuvioRepository.WorkerInput) throws -> [Stream] {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("popped-nuvio-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: folder) }
        let request = folder.appendingPathComponent("request")
        let result = folder.appendingPathComponent("result")
        try JSONEncoder().encode(input).write(to: request)
        try Data().write(to: result)
        let inputFile = try FileHandle(forReadingFrom: request)
        let outputFile = try FileHandle(forWritingTo: result)
        defer { try? inputFile.close(); try? outputFile.close() }

        let worker = Process()
        worker.executableURL = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
        worker.arguments = [command]
        worker.environment = [:]
        worker.currentDirectoryURL = folder
        worker.standardInput = inputFile
        worker.standardOutput = outputFile
        worker.standardError = FileHandle.nullDevice
        let exited = DispatchSemaphore(value: 0)
        worker.terminationHandler = { _ in exited.signal() }
        try worker.run()
        if exited.wait(timeout: .now() + 6) == .timedOut {
            if worker.isRunning { kill(worker.processIdentifier, SIGKILL) }
            worker.waitUntilExit()
            throw PopcornError("A Nuvio provider took too long.")
        }
        guard worker.terminationStatus == 0,
              let streams = try? JSONDecoder().decode([Stream].self, from: Data(contentsOf: result)) else {
            throw PopcornError("A Nuvio provider couldn’t run. Check its network hosts and runtime requirements.")
        }
        return streams
    }

    static func serve() -> Bool {
        guard let input = try? JSONDecoder().decode(NuvioRepository.WorkerInput.self,
                                                    from: FileHandle.standardInput.readDataToEndOfFile()),
              let output = evaluate(input), output.utf8.count <= 262_144 else { return false }
        FileHandle.standardOutput.write(Data(output.utf8))
        return true
    }

    private static func evaluate(_ input: NuvioRepository.WorkerInput) -> String? {
        guard let context = JSContext() else { return nil }
        let request: @convention(block) (String, String) -> String? = { url, options in
            fetch(url, options: options, input: input)
        }
        context.setObject(request, forKeyedSubscript: "__request" as NSString)
        if input.realDebridKey != nil {
            context.evaluateScript("""
                globalThis.global = globalThis;
                globalThis.SCRAPER_SETTINGS = Object.freeze({
                    debridProvider: 'realdebrid',
                    debridKey: '\(NuvioTorrentio.keyPlaceholder)'
                });
                """)
        }
        context.evaluateScript("""
            const module = { exports: {} };
            const exports = module.exports;
            const console = Object.freeze({ log() {}, warn() {}, error() {}, info() {}, debug() {} });
            const fetch = (url, options = {}) => Promise.resolve().then(() => {
                const raw = __request(String(url), JSON.stringify(options));
                if (raw == null) throw new Error('Provider request failed');
                const response = JSON.parse(raw);
                response.ok = response.status >= 200 && response.status < 300;
                response.text = () => Promise.resolve(response.body);
                response.json = () => Promise.resolve().then(() => JSON.parse(response.body));
                const values = response.headers;
                response.headers = { get: name => values[String(name).toLowerCase()] ?? null };
                return response;
            });
            """)
        context.evaluateScript(input.script)
        guard context.exception == nil else { return nil }
        let execute = context.evaluateScript("""
            (id, type, season, episode) => {
                Promise.resolve(module.exports.getStreams(id, type, season, episode)).then(streams => {
                    if (Array.isArray(streams)) globalThis.__result = JSON.stringify(streams.slice(0, 100));
                });
            }
            """)
        let season: Any = input.season.map { $0 as Any } ?? NSNull()
        let number: Any = input.episode.map { $0 as Any } ?? NSNull()
        execute?.call(withArguments: [input.id, input.type, season, number])
        guard let result = context.objectForKeyedSubscript("__result"), result.isString else { return nil }
        return result.toString()
    }

    private struct RequestOptions: Decodable {
        let method: String?
        let headers: [String: String]?
        let body: String?
    }

    private final class FetchResult: @unchecked Sendable {
        var value: String?
    }

    private static func fetch(_ rawURL: String, options: String, input: NuvioRepository.WorkerInput) -> String? {
        guard let url = webURL(rawURL),
              NuvioHTTP.permits(url, hosts: input.allowedHosts, testOrigin: input.testOrigin),
              let options = try? JSONDecoder().decode(RequestOptions.self, from: Data(options.utf8)) else { return nil }
        let method = options.method?.uppercased() ?? "GET"
        guard ["GET", "HEAD", "POST"].contains(method) else { return nil }
        var request = URLRequest(url: url)
        let authenticatedKey: String?
        if rawURL.contains(NuvioTorrentio.keyPlaceholder) {
            guard method == "GET", let key = input.realDebridKey,
                  let authenticated = NuvioTorrentio.authenticatedURL(url, key: key) else { return nil }
            request.url = authenticated
            authenticatedKey = key
        } else {
            authenticatedKey = nil
        }
        request.httpMethod = method
        if let body = options.body, method == "POST", body.utf8.count <= 262_144 { request.httpBody = Data(body.utf8) }
        for (key, value) in options.headers ?? [:] {
            guard ["accept", "content-type", "origin", "referer", "user-agent"].contains(key.lowercased()),
                  value.utf8.count <= 4096, !value.contains("\r"), !value.contains("\n") else { continue }
            request.setValue(value, forHTTPHeaderField: key)
        }
        let outgoing = request
        let completed = DispatchSemaphore(value: 0)
        let result = FetchResult()
        Task.detached {
            defer { completed.signal() }
            guard let (data, response) = try? await NuvioHTTP.load(outgoing, hosts: input.allowedHosts,
                                                                 testOrigin: input.testOrigin,
                                                                 allowRedirects: authenticatedKey == nil) else { return }
            let headers = response.allHeaderFields.reduce(into: [String: String]()) { values, entry in
                values[String(describing: entry.key).lowercased()] = String(describing: entry.value)
            }
            let body = String(decoding: data, as: UTF8.self)
            let payload: [String: Any] = ["status": response.statusCode,
                                          "headers": authenticatedKey == nil ? headers : [:],
                                          "url": authenticatedKey == nil ? response.url?.absoluteString ?? "" : rawURL,
                                          "body": authenticatedKey.map { body.replacingOccurrences(of: $0, with: NuvioTorrentio.keyPlaceholder) } ?? body]
            if let json = try? JSONSerialization.data(withJSONObject: payload) {
                result.value = String(decoding: json, as: UTF8.self)
            }
        }
        guard completed.wait(timeout: .now() + 5) == .success else { return nil }
        return result.value
    }
}
