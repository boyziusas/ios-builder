import Darwin
import Foundation
import Network

final class CaptionServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "lt.matas.RezkaLT.relay", attributes: .concurrent)
    private let token = UUID().uuidString
    private let source: Stream
    private let cues: [Cue]
    private let duration: Double
    private let files: [String: Data]
    private let language: String
    private let audio: URL?
    private let virtual: VirtualMovie?
    private var segmentDuration: Double {
        if duration.isFinite && duration > 0 { return duration }
        if let known = virtual?.duration, known.isFinite, known > 0 { return known }
        return 3600
    }
    private var fileName: String {
        if virtual != nil { return "file.mp4" }
        let ext = source.url.pathExtension.lowercased()
            .filter { $0.isLetter || $0.isNumber }
        return "file." + (ext.isEmpty ? "mp4" : ext)
    }
    private let fetcher = RelayFetcher()
    private let cacheLock = NSLock()
    private var segmentCache = [URL: (body: Data, type: String, at: Date)]()
    private var segmentBytes = 0
    private typealias Segment = (body: Data, type: String)
    private var inFlight = [URL: Task<Segment?, Never>]()
    private var closed = false
    private let logLock = NSLock()
    private var requestLog: [String] = []
    /// Diagnostic snapshot (method path range -> status bytes), newest last.
    var diagnosticLog: String {
        logLock.lock(); defer { logLock.unlock() }
        return requestLog.suffix(40).joined(separator: " | ")
    }
    func logRequest(_ entry: String) {
        logLock.lock()
        requestLog.append(entry)
        if requestLog.count > 200 { requestLog.removeFirst(requestLog.count - 200) }
        logLock.unlock()
    }
    private lazy var playlistSession: URLSession = {
        let config = URLSessionConfiguration.default
        config.allowsCellularAccess = true
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30
        return URLSession(configuration: config)
    }()
    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.default
        config.allowsCellularAccess = true
        config.httpMaximumConnectionsPerHost = 16
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 3600
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config, delegate: fetcher, delegateQueue: nil)
    }()

    init(
        source: Stream, cues: [Cue], duration: Double, language: String = "lt", audio: URL? = nil, virtual: VirtualMovie? = nil
    ) throws {
        listener = try NWListener(using: .tcp, on: .any)
        self.source = source
        self.cues = cues
        self.duration = duration
        self.language = language
        self.audio = audio
        self.virtual = virtual
        if !cues.isEmpty, duration.isFinite, duration > 0,
            let built = try? VTTPlaylist.build(
                source: URL(string: "https://media.invalid/main.m3u8")!, master: "#EXTM3U",
                cues: cues, duration: duration, language: language)
        {
            files = built.filter { $0.key != "main.m3u8" }.mapValues { Data($0.utf8) }
        } else {
            files = [:]
        }
        _ = session
        _ = playlistSession
    }

    func close() {
        cacheLock.lock()
        closed = true
        let jobs = Array(inFlight.values)
        inFlight.removeAll()
        segmentCache.removeAll()
        segmentBytes = 0
        cacheLock.unlock()
        jobs.forEach { $0.cancel() }
        listener.cancel()
        session.invalidateAndCancel()
        playlistSession.invalidateAndCancel()
    }

    static func wifi() -> String? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let head = list else { return nil }
        defer { freeifaddrs(head) }
        var cursor: UnsafeMutablePointer<ifaddrs>? = head
        var fallback: String?
        while let value = cursor?.pointee {
            cursor = value.ifa_next
            let name = String(cString: value.ifa_name)
            guard name.hasPrefix("en"), let address = value.ifa_addr,
                Int32(address.pointee.sa_family) == AF_INET
            else { continue }
            var buf = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(
                address, socklen_t(address.pointee.sa_len), &buf, socklen_t(NI_MAXHOST), nil, 0,
                NI_NUMERICHOST) == 0
            else { continue }
            let ip = String(cString: buf)
            if ip.hasPrefix("169.254.") { continue }
            if name == "en0" { return ip }
            if fallback == nil { fallback = ip }
        }
        return fallback
    }

    func open(localOnly:Bool = false) async throws -> URL {
        guard let ip = localOnly ? "127.0.0.1" : Self.wifi() else { throw Problem.captions }
        let signal = AsyncStream<UInt16>.makeStream()
        listener.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready: if let port = self?.listener.port { signal.continuation.yield(port.rawValue) }
            case .failed, .cancelled: signal.continuation.finish()
            default: break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { connection.cancel(); return }
            connection.start(queue: self.queue)
            self.read(connection, Data())
        }
        listener.start(queue: queue)
        for await port in signal.stream {
            signal.continuation.finish()
            let name = source.hls || !files.isEmpty || audio != nil ? "main.m3u8" : fileName
            if let url = URL(string: "http://\(ip):\(port)/\(token)/\(name)") { return url }
        }
        throw Problem.captions
    }

    private func read(_ client: NWConnection, _ input: Data) {
        client.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, done, error in
            guard let self, let data, error == nil, input.count + data.count <= 32768 else {
                client.cancel()
                return
            }
            let bytes = input + data
            guard bytes.range(of: Data("\r\n\r\n".utf8)) != nil else {
                if done { client.cancel() } else { self.read(client, bytes) }
                return
            }
            self.handle(client, String(decoding: bytes, as: UTF8.self))
        }
    }

    private func handle(_ client: NWConnection, _ request: String) {
        let lines = request.components(separatedBy: "\r\n")
        let parts = (lines.first ?? "").split(separator: " ").map { String($0) }
        let prefix = "/\(token)/"
        guard parts.count == 3, parts[0] == "GET" || parts[0] == "HEAD",
            parts[1].hasPrefix(prefix)
        else {
            respond(client, status: 404, type: "text/plain", body: Data())
            return
        }
        let headOnly = parts[0] == "HEAD"
        var range: String?
        for line in lines.dropFirst() where line.lowercased().hasPrefix("range:") {
            range = String(line.dropFirst(6)).trimmingCharacters(in: .whitespaces)
        }
        let path = String(parts[1].dropFirst(prefix.count))
        logRequest("\(parts[0]) \(path) range=\(range ?? "-")")
        if let body = files[path] {
            let mime = path.hasSuffix(".vtt") ? "text/vtt; charset=utf-8" : "application/vnd.apple.mpegurl"
            respond(client, status: 200, type: mime, body: headOnly ? Data() : body, length: body.count)
            return
        }
        if path == "main.m3u8" {
            if let audio, !source.hls {
                var text = "#EXTM3U\n#EXT-X-VERSION:6\n#EXT-X-INDEPENDENT-SEGMENTS\n"
                text += "#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"rzaudio\",NAME=\"Audio\",DEFAULT=YES,AUTOSELECT=YES,URI=\"audio.m3u8\"\n"
                text += "#EXT-X-STREAM-INF:BANDWIDTH=80000000,CLOSED-CAPTIONS=NONE,AUDIO=\"rzaudio\"\nmedia.m3u8\n"
                _ = audio
                let body = Data(text.utf8)
                respond(
                    client, status: 200, type: "application/vnd.apple.mpegurl",
                    body: headOnly ? Data() : body, length: body.count)
            } else if source.hls {
                playlist(client, upstream: source.url, master: true, headOnly: headOnly)
            } else if !files.isEmpty {
                var text = "#EXTM3U\n#EXT-X-VERSION:6\n#EXT-X-INDEPENDENT-SEGMENTS\n"
                text += "#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID=\"rzimport\",NAME=\"RezkaLT\",LANGUAGE=\"\(language)\",AUTOSELECT=YES,DEFAULT=YES,FORCED=NO,CHARACTERISTICS=\"public.accessibility.transcribes-spoken-dialog\",URI=\"captions.m3u8\"\n"
                text += "#EXT-X-STREAM-INF:BANDWIDTH=80000000,CLOSED-CAPTIONS=NONE,SUBTITLES=\"rzimport\"\n"
                text += "media.m3u8\n"
                let body = Data(text.utf8)
                respond(
                    client, status: 200, type: "application/vnd.apple.mpegurl",
                    body: headOnly ? Data() : body, length: body.count)
            } else {
                proxy(client, upstream: source.url, range: range, headOnly: headOnly)
            }
            return
        }
        if path == "media.m3u8" {
            let segment = source.url.isFileURL ? fileName : "r/" + RelayPlaylist.token(source.url)
            let text = "#EXTM3U\n#EXT-X-VERSION:6\n#EXT-X-PLAYLIST-TYPE:VOD\n#EXT-X-TARGETDURATION:\(max(1, Int(segmentDuration.rounded(.up))))\n#EXT-X-MEDIA-SEQUENCE:0\n#EXTINF:\(segmentDuration),\n\(segment)\n#EXT-X-ENDLIST\n"
            let body = Data(text.utf8)
            respond(client, status: 200, type: "application/vnd.apple.mpegurl", body: headOnly ? Data() : body, length: body.count)
            return
        }
        if path == "audio.m3u8", let audio {
            let segment = "r/" + RelayPlaylist.token(audio)
            let text = "#EXTM3U\n#EXT-X-VERSION:6\n#EXT-X-PLAYLIST-TYPE:VOD\n#EXT-X-TARGETDURATION:\(max(1, Int(segmentDuration.rounded(.up))))\n#EXT-X-MEDIA-SEQUENCE:0\n#EXTINF:\(segmentDuration),\n\(segment)\n#EXT-X-ENDLIST\n"
            let body = Data(text.utf8)
            respond(client, status: 200, type: "application/vnd.apple.mpegurl", body: headOnly ? Data() : body, length: body.count)
            return
        }
        if path == fileName {
            proxy(client, upstream: source.url, range: range, headOnly: headOnly)
            return
        }
        if !source.url.isFileURL, path.hasPrefix("r/"), let upstream = RelayPlaylist.untoken(String(path.dropFirst(2))) {
            let lowerPath = upstream.path.lowercased()
            if upstream.pathExtension.lowercased() == "m3u8" || lowerPath.contains("manifest") || lowerPath.contains("hls_playlist") {
                playlist(client, upstream: upstream, master: false, headOnly: headOnly)
            } else {
                proxy(client, upstream: upstream, range: range, headOnly: headOnly)
            }
            return
        }
        respond(client, status: 404, type: "text/plain", body: Data())
    }

    private func upstreamRequest(_ url: URL, range: String? = nil) -> URLRequest {
        let host = url.host?.lowercased() ?? ""
        let isGoogleVideo = host == "googlevideo.com" || host.hasSuffix(".googlevideo.com")
        var request: URLRequest
        if isGoogleVideo {
            request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        } else {
            request = Net.request(url, ref: source.referer, seconds: 30)
        }
        request.setValue("*/*", forHTTPHeaderField: "Accept")
        if !isGoogleVideo, let cookies = HTTPCookieStorage.shared.cookies(for: url), !cookies.isEmpty {
            let header = cookies.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
            request.setValue(header, forHTTPHeaderField: "Cookie")
        }
        if let range { request.setValue(range, forHTTPHeaderField: "Range") }
        return request
    }

    private func playlist(_ client: NWConnection, upstream: URL, master: Bool, headOnly: Bool) {
        Task { [self] in
            do {
                let (bytes, response) = try await playlistSession.data(for: upstreamRequest(upstream))
                let final = try Net.validate(response)
                let text = String(decoding: bytes, as: UTF8.self)
                guard text.contains("#EXTM3U") else { throw Problem.stream }
                if !headOnly && !master { prefetchSegments(from: text, base: final) }
                let rewritten =
                    master
                    ? RelayPlaylist.rewrite(text, base: final, prefix: "r/", captions: !files.isEmpty, language: language)
                    : RelayPlaylist.media(text, base: final, prefix: "")
                let fixed = master ? rewritten : Self.fixMediaPrefix(rewritten)
                let body = Data(fixed.utf8)
                respond(
                    client, status: 200, type: "application/vnd.apple.mpegurl",
                    body: headOnly ? Data() : body, length: body.count)
            } catch {
                respond(client, status: 502, type: "text/plain", body: Data())
            }
        }
    }

    private static func fixMediaPrefix(_ text: String) -> String {
        text.components(separatedBy: "\n").map { line in
            if line.hasPrefix("#") {
                return line.replacingOccurrences(of: "URI=\"", with: "URI=\"../r/")
                    .replacingOccurrences(of: "URI=\"../r/../r/", with: "URI=\"../r/")
                    .replacingOccurrences(of: "URI=\"../r/r/", with: "URI=\"../r/")
            }
            if line.isEmpty || line.hasPrefix("../r/") { return line }
            if line.hasPrefix("r/") { return "../" + line }
            return "../r/" + line
        }.joined(separator: "\n")
    }

    private static func segmentLike(_ url: URL) -> Bool {
        ["ts", "m4s", "aac", "mp3", "vtt"].contains(url.pathExtension.lowercased())
    }

    private func cachedSegment(_ url: URL) -> (body: Data, type: String)? {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        guard let hit = segmentCache[url], Date().timeIntervalSince(hit.at) < 180 else {
            return nil
        }
        return (hit.body, hit.type)
    }

    private func storeSegment(_ url: URL, body: Data, type: String) {
        guard body.count <= 16_777_216 else { return }
        cacheLock.lock()
        guard !closed else { cacheLock.unlock(); return }
        if let old = segmentCache[url] { segmentBytes -= old.body.count }
        segmentCache[url] = (body, type, Date())
        segmentBytes += body.count
        while segmentBytes > 50_331_648 || segmentCache.count > 40, let oldest = segmentCache.min(by: { $0.value.at < $1.value.at }) {
            segmentBytes -= oldest.value.body.count
            segmentCache[oldest.key] = nil
        }
        cacheLock.unlock()
    }

    private func releaseFlight(_ url: URL) {
        cacheLock.lock()
        inFlight[url] = nil
        cacheLock.unlock()
    }

    private func segmentJob(_ url: URL, prefetch: Bool) -> Task<Segment?, Never>? {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        guard !closed else { return nil }
        if let task = inFlight[url] { return task }
        guard prefetch, inFlight.count < 3 else { return nil }
        let task = Task<Segment?, Never> { [weak self] in
            guard let self else { return nil }
            defer { self.releaseFlight(url) }
            if let cached = self.cachedSegment(url) { return cached }
            var request = self.upstreamRequest(url)
            request.timeoutInterval = 5
            guard let (file, response) = try? await self.playlistSession.download(for: request) else { return nil }
            defer { try? FileManager.default.removeItem(at: file) }
            guard !Task.isCancelled, let http = response as? HTTPURLResponse,
                http.statusCode == 200, !(http.mimeType ?? "").hasPrefix("text/html"),
                let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                size > 0, size <= 16_777_216, let bytes = try? Data(contentsOf: file)
            else { return nil }
            let type = http.value(forHTTPHeaderField: "Content-Type") ?? Self.mime(url.pathExtension)
            self.storeSegment(url, body: bytes, type: type)
            return (bytes, type)
        }
        inFlight[url] = task
        return task
    }

    private func prefetchSegments(from playlist: String, base: URL) {
        guard !playlist.contains("#EXT-X-BYTERANGE"), playlist.contains("#EXTINF:") else { return }
        var count = 0
        for part in playlist.components(separatedBy: .newlines) {
            let line = part.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#"),
                let resolved = HTML.link(line, at: base), Self.segmentLike(resolved),
                resolved.scheme == "https", resolved.host == base.host
            else { continue }
            if cachedSegment(resolved) == nil { _ = segmentJob(resolved, prefetch: true) }
            count += 1
            if count == 3 { break }
        }
    }

    private func proxy(_ client: NWConnection, upstream: URL, range: String?, headOnly: Bool) {
        if upstream.isFileURL {
            fileProxy(client, url: upstream, range: range, headOnly: headOnly)
            return
        }
        if range == nil, Self.segmentLike(upstream) {
            if let hit = cachedSegment(upstream) {
                respond(
                    client, status: 200, type: hit.type,
                    body: headOnly ? Data() : hit.body, length: hit.body.count)
                return
            }
            if !headOnly, let flight = segmentJob(upstream, prefetch: false) {
              Task { [self] in
                if let hit = await flight.value {
                    respond(
                        client, status: 200, type: hit.type,
                        body: hit.body, length: hit.body.count)
                } else {
                    let task = session.dataTask(with: upstreamRequest(upstream))
                    fetcher.register(task, client: client, headOnly: headOnly, range: range)
                    task.resume()
                }
              }
              return
            }
        }
        let task = session.dataTask(with: upstreamRequest(upstream, range: range))
        fetcher.register(task, client: client, headOnly: headOnly, range: range)
        task.resume()
    }

    private func fileProxy(_ client: NWConnection, url: URL, range: String?, headOnly: Bool) {
        queue.async {
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            guard let handle = try? FileHandle(forReadingFrom: url),
                let fileSize = try? handle.seekToEnd()
            else {
                self.respond(client, status: 404, type: "text/plain", body: Data())
                return
            }
            let size = self.virtual.map { UInt64($0.count) } ?? fileSize
            var start: UInt64 = 0
            var end = size > 0 ? size - 1 : 0
            var status = 200
            if let range, range.hasPrefix("bytes=") {
                let firstRange = range.dropFirst(6).split(separator: ",").first.map(String.init) ?? ""
                let pieces = firstRange.split(separator: "-", omittingEmptySubsequences: false)
                if pieces.count == 2 {
                    if let first = UInt64(pieces[0]) {
                        start = first
                        if let last = UInt64(pieces[1]) { end = min(last, end) }
                    } else if let suffix = UInt64(pieces[1]), suffix > 0 {
                        start = size > suffix ? size - suffix : 0
                    }
                    status = 206
                }
            }
            if status == 206 && (start >= size || start > end) {
                let error = "HTTP/1.1 416 Range Not Satisfiable\r\nContent-Range: bytes */\(size)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                self.finish(client, Data(error.utf8))
                try? handle.close()
                return
            }
            let length = size == 0 ? 0 : Int(end - start + 1)
            self.logRequest("file -> \(status) \(start)-\(end)/\(size) len=\(length) head=\(headOnly)")
            var head = "HTTP/1.1 \(status) \(status == 206 ? "Partial Content" : "OK")\r\n"
            head += "Content-Type: \(Self.mime(self.virtual == nil ? url.pathExtension : "mp4"))\r\n"
            head += "Content-Length: \(length)\r\nAccept-Ranges: bytes\r\nCache-Control: no-store\r\nConnection: close\r\n"
            if status == 206 { head += "Content-Range: bytes \(start)-\(end)/\(size)\r\n" }
            head += "\r\n"
            let done = headOnly || length == 0
            if done {
                self.finish(client, Data(head.utf8))
                try? handle.close()
                return
            }
            client.send(content: Data(head.utf8), completion: .contentProcessed { error in
                if error != nil { client.cancel() }
            })
            if self.virtual == nil { try? handle.seek(toOffset: start) }
            let base = Int(start)
            var remaining = length
            func pump() {
                guard remaining > 0 else {
                    client.cancel()
                    try? handle.close()
                    return
                }
                let chunk: Data?
                if let movie = self.virtual {
                    chunk = movie.read(offset: base + (length - remaining), count: min(262144, remaining))
                } else {
                    chunk = try? handle.read(upToCount: min(262144, remaining))
                }
                guard let chunk, !chunk.isEmpty else {
                    client.cancel()
                    try? handle.close()
                    return
                }
                remaining -= chunk.count
                let last = remaining == 0
                client.send(content: chunk, isComplete: last, completion: .contentProcessed { error in
                    if error != nil || last { try? handle.close(); client.cancel(); return }
                    pump()
                })
            }
            pump()
        }
    }

    static func mime(_ ext: String) -> String {
        switch ext.lowercased() {
        case "mp4", "m4v": return "video/mp4"
        case "mov": return "video/quicktime"
        case "mkv": return "video/x-matroska"
        case "webm": return "video/webm"
        case "avi": return "video/x-msvideo"
        case "ts", "m2ts", "mts": return "video/mp2t"
        case "ogv": return "video/ogg"
        case "flv": return "video/x-flv"
        case "wmv": return "video/x-ms-wmv"
        case "3gp": return "video/3gpp"
        case "m4s": return "video/iso.segment"
        case "aac": return "audio/aac"
        case "mp3": return "audio/mpeg"
        case "vtt": return "text/vtt; charset=utf-8"
        default: return "application/octet-stream"
        }
    }

    // Graceful FIN after the final bytes. Cancelling an NWConnection
    // right after .contentProcessed can RST the socket and truncate
    // unacknowledged data; AVPlayer/the TV then stalls re-requesting
    // ranges and never starts (imported MKV AirPlay glitch).
    private func finish(_ client: NWConnection, _ content: Data? = nil) {
        client.send(content: content, isComplete: true,
                    completion: .contentProcessed { _ in client.cancel() })
    }

    private func respond(
        _ client: NWConnection, status: Int, type: String, body: Data, length: Int? = nil
    ) {
        let reason = status == 200 ? "OK" : status == 404 ? "Not Found" : "Bad Gateway"
        var head = "HTTP/1.1 \(status) \(reason)\r\nContent-Type: \(type)\r\n"
        head += "Content-Length: \(length ?? body.count)\r\nAccept-Ranges: bytes\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
        var output = Data(head.utf8)
        output.append(body)
        finish(client, output)
    }
}

private final class RelayFetcher: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private struct Pipe {
        let client: NWConnection
        let headOnly: Bool
        var rangeStart: Int64?
        var rangeEnd: Int64?
        var rangeSuffix: Int64?
        var skip: Int64 = 0
        var remaining: Int64 = -1
        var sentHead = false
        var pending = 0
        var paused = false
    }
    private let lock = NSLock()
    private var pipes = [Int: Pipe]()

    func register(_ task: URLSessionDataTask, client: NWConnection, headOnly: Bool, range: String? = nil) {
        var pipe = Pipe(client: client, headOnly: headOnly)
        if let range, range.hasPrefix("bytes=") {
            let first = range.dropFirst(6).split(separator: ",").first.map(String.init) ?? ""
            let pieces = first.split(separator: "-", omittingEmptySubsequences: false)
            if pieces.count == 2 {
                if let start = Int64(pieces[0]) {
                    pipe.rangeStart = start
                    pipe.rangeEnd = Int64(pieces[1])
                } else if let suffix = Int64(pieces[1]), suffix > 0 {
                    pipe.rangeSuffix = suffix
                }
            }
        }
        lock.lock()
        pipes[task.taskIdentifier] = pipe
        lock.unlock()
    }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        lock.lock()
        let pipe = pipes[dataTask.taskIdentifier]
        lock.unlock()
        guard var current = pipe else {
            completionHandler(.allow)
            return
        }
        guard let http = response as? HTTPURLResponse else {
            completionHandler(.cancel)
            return
        }
        // Upstream ignored our Range and sent the whole file with 200.
        // A TV expecting 206 restarts from 0, so synthesize the partial
        // response locally: skip to the start, stop at the end.
        let total = http.expectedContentLength
        var status = http.statusCode
        var contentRange: String?
        var contentLength = total
        if status == 200, total > 0,
           current.rangeStart != nil || current.rangeSuffix != nil {
            let start = current.rangeStart ?? max(0, total - (current.rangeSuffix ?? 0))
            if start >= total {
                let head = "HTTP/1.1 416 Range Not Satisfiable\r\n"
                    + "Content-Range: bytes */\(total)\r\nContent-Length: 0\r\n"
                    + "Connection: close\r\n\r\n"
                current.client.send(content: Data(head.utf8), isComplete: true,
                                    completion: .contentProcessed { _ in current.client.cancel() })
                completionHandler(.cancel)
                lock.lock(); pipes[dataTask.taskIdentifier] = nil; lock.unlock()
                return
            }
            let end = min(current.rangeEnd ?? (total - 1), total - 1)
            current.skip = start
            current.remaining = end - start + 1
            status = 206
            contentLength = current.remaining
            contentRange = "bytes \(start)-\(end)/\(total)"
        }
        current.sentHead = true
        lock.lock()
        pipes[dataTask.taskIdentifier] = current
        lock.unlock()
        let reason = HTTPURLResponse.localizedString(forStatusCode: status)
        var head = "HTTP/1.1 \(status) \(reason)\r\n"
        let type = http.value(forHTTPHeaderField: "Content-Type") ?? CaptionServer.mime(
            http.url?.pathExtension ?? "")
        head += "Content-Type: \(type)\r\n"
        if contentLength >= 0 {
            head += "Content-Length: \(contentLength)\r\n"
        }
        if let contentRange {
            head += "Content-Range: \(contentRange)\r\n"
        }
        for name in ["Content-Range", "Accept-Ranges"] {
            if name == "Content-Range" && contentRange != nil { continue }
            if let value = http.value(forHTTPHeaderField: name) {
                head += "\(name): \(value)\r\n"
            }
        }
        if http.value(forHTTPHeaderField: "Accept-Ranges") == nil {
            head += "Accept-Ranges: bytes\r\n"
        }
        head += "Cache-Control: no-store\r\nConnection: close\r\n\r\n"
        let isHead = current.headOnly
        current.client.send(content: Data(head.utf8), isComplete: isHead, completion: .contentProcessed { _ in
            if isHead { current.client.cancel() }
        })
        completionHandler(isHead ? .cancel : .allow)
        if isHead {
            lock.lock()
            pipes[dataTask.taskIdentifier] = nil
            lock.unlock()
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        guard var pipe = pipes[dataTask.taskIdentifier] else {
            lock.unlock()
            return
        }
        var chunk = data
        if pipe.skip > 0 {
            let drop = min(Int64(chunk.count), pipe.skip)
            pipe.skip -= drop
            chunk = chunk.dropFirst(Int(drop))
        }
        if pipe.remaining >= 0 {
            if Int64(chunk.count) > pipe.remaining {
                chunk = chunk.prefix(Int(pipe.remaining))
            }
            pipe.remaining -= Int64(chunk.count)
        }
        let finishedRange = pipe.remaining == 0
        pipe.pending += chunk.count
        if pipe.pending > 16_777_216 && !pipe.paused {
            pipe.paused = true
            dataTask.suspend()
        }
        pipes[dataTask.taskIdentifier] = pipe
        lock.unlock()
        if chunk.isEmpty {
            if finishedRange { dataTask.cancel() }
            return
        }
        let sent = chunk.count
        pipe.client.send(content: chunk, completion: .contentProcessed { [weak self] _ in
            guard let self else { return }
            self.lock.lock()
            if var current = self.pipes[dataTask.taskIdentifier] {
                current.pending -= sent
                if current.pending <= 4_194_304 && current.paused {
                    current.paused = false
                    dataTask.resume()
                }
                self.pipes[dataTask.taskIdentifier] = current
            }
            self.lock.unlock()
        })
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?
    ) {
        lock.lock()
        let pipe = pipes.removeValue(forKey: task.taskIdentifier)
        lock.unlock()
        guard let pipe else { return }
        if !pipe.sentHead {
            let head =
                "HTTP/1.1 502 Bad Gateway\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
            pipe.client.send(content: Data(head.utf8), isComplete: true, completion: .contentProcessed { _ in
                pipe.client.cancel()
            })
        } else {
            pipe.client.send(content: nil, isComplete: true, completion: .contentProcessed { _ in
                pipe.client.cancel()
            })
        }
    }

}
