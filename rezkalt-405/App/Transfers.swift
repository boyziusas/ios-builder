import AVFoundation
import Foundation
import SwiftUI
import UserNotifications

struct DownloadPlan: Sendable {
    var server: ViewingServer
    var variant: QualityVariant?
    var quality: String?
    var container: String?
}

struct Download: Identifiable, Codable, Equatable {
    let key: PlayKey
    var imported = false
    var path: String?
    var bookmark: Data?
    var progress: Double?
    var issue: Problem?
    var paused: Bool?
    var resumeOnActive: Bool?
    var server: String?
    var playable: Bool?
    var container: String?
    var quality: String?
    var bytes: Int64?
    var origin: String?
    var detail: String {
        var parts = [String]()
        if let origin { parts.append(origin) }
        else if let server, let known = ViewingServer(rawValue: server) { parts.append(known.label) }
        if let container { parts.append(container) }
        if let quality { parts.append(quality) }
        if let bytes, bytes > 0 {
            parts.append(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
        }
        return parts.joined(separator: " · ")
    }
    var canPlay: Bool {
        if let playable { return playable }
        let ext = (path ?? "").split(separator: ".").last.map { String($0) }?.lowercased() ?? ""
        return !["mkv", "webm", "avi"].contains(ext)
    }
    var id: String { key.id }
    var running: Bool { issue == nil && path == nil && bookmark == nil }
    var url: URL? {
        if let path {
            return URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(path)
        }
        guard let bookmark else { return nil }
        var stale = false
        guard
            let resolved = try? URL(
                resolvingBookmarkData: bookmark, options: [.withoutUI], relativeTo: nil,
                bookmarkDataIsStale: &stale)
        else { return nil }
        DownloadAccess.retain(resolved)
        return resolved
    }
}

enum DownloadAccess {
    private static let lock = NSLock()
    private static var retained = Set<String>()
    static func retain(_ url: URL) {
        lock.lock()
        defer { lock.unlock() }
        if retained.insert(url.path).inserted {
            _ = url.startAccessingSecurityScopedResource()
        }
    }
    static func release(_ url: URL) {
        lock.lock()
        defer { lock.unlock() }
        if retained.remove(url.path) != nil {
            url.stopAccessingSecurityScopedResource()
        }
    }
}

extension Problem: Codable {}

final class TransferDelegate: NSObject, URLSessionDownloadDelegate, AVAssetDownloadDelegate, @unchecked Sendable {
    private let send: @MainActor @Sendable (String, Event) -> Void
    private var sentAt = [String: TimeInterval]()
    enum Event: Sendable {
        case progress(Double, Int64?)
        case saved(URL)
        case failed(Problem)
        case finished
    }

    init(send: @escaping @MainActor @Sendable (String, Event) -> Void) { self.send = send }


    private func signal(_ task: URLSessionTask, _ event: Event) {
        guard let id = task.taskDescription else { return }
        switch event {
        case .progress(let value, _):
            let now = ProcessInfo.processInfo.systemUptime
            if value < 1, now - (sentAt[id] ?? -1) < 0.15 { return }
            sentAt[id] = now
        default:
            sentAt.removeValue(forKey: id)
        }
        DispatchQueue.main.async { [send] in send(id, event) }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        do {
            guard let response = downloadTask.response else { throw Problem.stream }
            let url = try Net.validate(response)
            guard !(response.mimeType?.contains("html") ?? false) else { throw Problem.stream }
            let ext = url.pathExtension.lowercased()
            let byMime: [String: String] = [
                "video/mp4": "mp4", "video/quicktime": "mov", "video/x-matroska": "mkv",
                "video/webm": "webm", "video/x-msvideo": "avi", "video/mp2t": "ts",
            ]
            let suffix = ["m4v", "mov", "mp4", "mkv", "webm", "avi", "ts"].contains(ext)
                ? ext : (byMime[response.mimeType ?? ""] ?? "mp4")
            let target = try Self.target(
                suffix, inDocuments: downloadTask.taskDescription?.hasPrefix("documents-") == true)
            try FileManager.default.moveItem(at: location, to: target)
            signal(downloadTask, .saved(target))
        } catch { signal(downloadTask, .failed(Problem.classify(error))) }
    }

    static func target(_ suffix: String, inDocuments: Bool = false) throws -> URL {
        let folder = (inDocuments ? URL.documentsDirectory : URL.applicationSupportDirectory).appendingPathComponent(
            "Video")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent(UUID().uuidString).appendingPathExtension(suffix)
    }

    func urlSession(
        _ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64
    ) {
        if totalBytesExpectedToWrite > 0 {
            signal(downloadTask, .progress(
                Double(totalBytesWritten) / Double(totalBytesExpectedToWrite), totalBytesExpectedToWrite))
        }
    }

    func urlSession(_ session: URLSession, assetDownloadTask: AVAssetDownloadTask, didFinishDownloadingTo location: URL)
    {
        signal(assetDownloadTask, .saved(location))
    }

    func urlSession(
        _ session: URLSession, assetDownloadTask: AVAssetDownloadTask, didLoad timeRange: CMTimeRange,
        totalTimeRangesLoaded loadedTimeRanges: [NSValue], timeRangeExpectedToLoad: CMTimeRange
    ) {
        let duration = timeRangeExpectedToLoad.duration.seconds
        if duration > 0 {
            let loaded = loadedTimeRanges.reduce(0.0) { $0 + $1.timeRangeValue.duration.seconds }
            signal(assetDownloadTask, .progress(loaded / duration, nil))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error { signal(task, .failed(Problem.classify(error))) } else { signal(task, .finished) }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        if let identifier = session.configuration.identifier {
            Task { @MainActor in Background.finish(identifier) }
        }
    }
}

enum AppOrientation {
    @MainActor static var mask: UIInterfaceOrientationMask = .all
}

@MainActor
final class Background: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(
        _ application: UIApplication,
        supportedInterfaceOrientationsFor window: UIWindow?
    ) -> UIInterfaceOrientationMask { AppOrientation.mask }
    static var completions = [String: () -> Void]()
    static func finish(_ identifier: String) { completions.removeValue(forKey: identifier)?() }
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }
    func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions { [.banner, .sound, .badge] }
    func application(
        _ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
        completionHandler: @escaping () -> Void
    ) {
        Self.completions[identifier] = completionHandler
        _ = Transfers.shared
    }
}

@MainActor
@Observable
final class Transfers {
    static let shared = Transfers()
    private(set) var files = [Download]()
    @ObservationIgnored private var tasks = [String: URLSessionTask]()
    @ObservationIgnored private var workers = [String: Task<Void, Never>]()
    @ObservationIgnored private var jobs = [String: String]()
    @ObservationIgnored private var retries = [String: Int]()
    @ObservationIgnored private var activeStreams = [String:Stream]()
    @ObservationIgnored private var rejectedURLs = [String:Set<URL>]()
    @ObservationIgnored private var routes = [String:Episode]()
    @ObservationIgnored private var direct: URLSession!
    @ObservationIgnored private var hls: AVAssetDownloadURLSession!
    @ObservationIgnored private var inBackground = false
    private let state = URL.applicationSupportDirectory.appendingPathComponent("transfers.json")
    private(set) var active = 0
    var notice: String?
    @ObservationIgnored private var validating = Set<String>()
    private func recount() {
        let count = files.lazy.filter { $0.running && $0.paused != true }.count
        if active != count { active = count }
    }

    private init() {
        if let bytes = try? Data(contentsOf: state), let items = try? JSONDecoder().decode([Download].self, from: bytes)
        {
            files = items
        }
        let delegate = TransferDelegate { [weak self] token, event in self?.receive(token, event) }
        func config(_ suffix: String) -> URLSessionConfiguration {
            let value = URLSessionConfiguration.background(withIdentifier: "lt.matas.RezkaLT." + suffix)
            value.allowsCellularAccess = true
            value.allowsConstrainedNetworkAccess = true
            value.allowsExpensiveNetworkAccess = true
            value.isDiscretionary = false
            value.httpMaximumConnectionsPerHost = 8
            value.timeoutIntervalForRequest = 120
            value.timeoutIntervalForResource = 86400
            return value
        }
        let callbacks = OperationQueue()
        callbacks.maxConcurrentOperationCount = 1
        callbacks.qualityOfService = .utility
        direct = URLSession(configuration: config("direct"), delegate: delegate, delegateQueue: callbacks)
        hls = AVAssetDownloadURLSession(
            configuration: config("hls"), assetDownloadDelegate: delegate, delegateQueue: callbacks)
        jobs = UserDefaults.standard.dictionary(forKey: "tokens") as? [String: String] ?? [:]
        recount()
        let previous = Set(files.filter(\.running).map(\.id))
        Task {
            let ordinary = await direct.allTasks
            let adaptive = await hls.allTasks
            for running in ordinary + adaptive {
                if let token = running.taskDescription, let id = jobs[token] {
                    tasks[id] = running
                    if let i = files.firstIndex(where: { $0.id == id }) {
                        files[i].paused = running.state == .suspended
                        if files[i].resumeOnActive == true && !inBackground {
                            if running.state == .suspended { running.resume() }
                            files[i].resumeOnActive = nil
                            files[i].paused = false
                        }
                    }
                }
            }
            for i in files.indices
            where previous.contains(files[i].id) && files[i].running && tasks[files[i].id] == nil
                && workers[files[i].id] == nil
            {
                files[i].issue = .offline
            }
            persist()
        }
    }

    func transition(background: Bool) {
        inBackground = background
        for index in files.indices where files[index].running {
            guard let task = tasks[files[index].id] else { continue }
            if background && !Preferences.shared.background && task.state == .running {
                task.suspend()
                files[index].paused = true
                files[index].resumeOnActive = true
            } else if (!background || Preferences.shared.background) && files[index].resumeOnActive == true {
                if task.state == .suspended { task.resume() }
                files[index].paused = false
                files[index].resumeOnActive = nil
            }
        }
        persist()
    }

    func togglePause(_ id: String) {
        guard let index = files.firstIndex(where: { $0.id == id }), files[index].running else { return }
        files[index].resumeOnActive = nil
        if let task = tasks[id] {
            switch task.state {
            case .running: task.suspend()
            case .suspended: task.resume()
            default: return
            }
            files[index].paused = task.state == .suspended
        } else {
            files[index].paused = files[index].paused != true
        }
        persist()
    }

    private func persist() {
        recount()
        UserDefaults.standard.set(jobs, forKey: "tokens")
        try? FileManager.default.createDirectory(
            at: state.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(files).write(to: state, options: .atomic)
    }

    private func forgetTransfer(_ id:String) {
        retries[id] = nil
        rejectedURLs[id] = nil
        activeStreams[id] = nil
        routes[id] = nil
    }

    private func receive(_ token: String, _ event: TransferDelegate.Event) {
        guard let id = jobs[token], let i = files.firstIndex(where: { $0.id == id }) else {
            if case .saved(let url) = event { try? FileManager.default.removeItem(at: url) }
            return
        }
        switch event {
        case .progress(let value, let total):
            if let total, total > 0 { files[i].bytes = total }
            guard value.isFinite && value - (files[i].progress ?? -1) >= 0.005 else { return }
            files[i].progress = min(1, max(0, value))
            return
        case .saved(let url):
            let prefix = URL(fileURLWithPath: NSHomeDirectory()).resolvingSymlinksInPath().path + "/"
            let path = url.resolvingSymlinksInPath().path
            guard path.hasPrefix(prefix) else {
                files[i].issue = .file
                files[i].paused = nil
                persist()
                return
            }
            validating.insert(id)
            files[i].paused = nil
            files[i].progress = nil
            persist()
            let relative = String(path.dropFirst(prefix.count))
            Task { [weak self] in
                let checked = await Self.checkDownloaded(url)
                guard let self else { return }
                guard let index = self.files.firstIndex(where: { $0.id == id }),
                    self.jobs[token] == id, self.files[index].path == nil
                else {
                    try? FileManager.default.removeItem(at: url)
                    return
                }
                self.validating.remove(id)
                if checked.0 {
                    self.forgetTransfer(id)
                    self.files[index].path = relative
                    self.files[index].issue = nil
                    self.files[index].progress = 1
                    self.files[index].playable = true
                    self.files[index].container = Self.containerName(url)
                    self.files[index].bytes = Self.byteSize(url)
                    if self.files[index].quality == nil { self.files[index].quality = checked.1 }
                    self.jobs[token] = nil
                    self.tasks[id] = nil
                    self.persist()
                } else {
                    try? FileManager.default.removeItem(at: url)
                    self.receive(token, .failed(.stream))
                }
            }
            return
        case .failed(let issue):
            tasks[id] = nil
            jobs[token] = nil
            validating.remove(id)
            let attempt = retries[id] ?? 0
            let last = activeStreams.removeValue(forKey:id)
            if let last {
                Task { await Sources.shared.invalidate(last) }
                if [.stream,.page,.blocked,.missing,.verification].contains(issue) {
                    rejectedURLs[id,default:[]].insert(last.url)
                }
            }
            // Do not re-download an HTML error or repeat a full, failed Auto search.
            let temporary = [.timeout, .offline, .unavailable] as [Problem]
            if !files[i].imported, attempt < 2, files[i].paused != true,
               (temporary.contains(issue) || (last != nil && rejectedURLs[id]?.isEmpty == false))
            {
                retries[id] = attempt + 1
                let key = files[i].key
                let chosen = files[i].server.flatMap(ViewingServer.init(rawValue:))
                files[i].issue = nil
                files[i].progress = nil
                persist()
                let retryNumber = attempt + 1
                Task { [weak self] in
                    try? await Task.sleep(for: .seconds(2))
                    guard let self, self.retries[id] == retryNumber,
                      let queued = self.files.first(where: { $0.id == id && $0.running }),
                      self.tasks[id] == nil else { return }
                    self.start(key, episode:self.routes[id], server:chosen, retrying:true, paused:queued.paused == true)
                }
                return
            }
            forgetTransfer(id)
            files[i].paused = nil
            files[i].issue = issue
        case .finished:
            if validating.contains(id) {
                tasks[id] = nil
                return
            }
            if files[i].path == nil && files[i].issue == nil { files[i].issue = .file }
            forgetTransfer(id)
            files[i].paused = nil
            jobs[token] = nil
            tasks[id] = nil
        }
        persist()
    }

    static func containerName(_ url: URL) -> String {
        let ext = url.pathExtension.lowercased()
        if ext == "movpkg" { return "HLS (.movpkg)" }
        return ext.isEmpty ? "MP4" : ext.uppercased()
    }

    static func byteSize(_ url: URL) -> Int64? {
        var total: Int64 = 0
        if let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey]) {
            if values.isDirectory != true { return values.fileSize.map(Int64.init) }
        }
        guard let walker = FileManager.default.enumerator(
            at: url, includingPropertiesForKeys: [.fileSizeKey]) else { return nil }
        for case let file as URL in walker {
            if let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                total += Int64(size)
            }
        }
        return total > 0 ? total : nil
    }

    static func checkDownloaded(_ url: URL) async -> (Bool, String?) {
        // An offline HLS package may have no single natural size. Validate the
        // video and its timeline separately from the optional resolution label.
        let checked = try? await Deadline.run(20) { () async throws -> (Bool,String?) in
            let asset = AVURLAsset(url: url)
            guard try await asset.load(.isPlayable) else { throw Problem.stream }
            let tracks = try await asset.loadTracks(withMediaType: .video)
            let duration = try await asset.load(.duration)
            guard duration.seconds.isFinite, duration.seconds > 0.5 else { throw Problem.stream }
            if let track = tracks.first {
                let size = try? await track.load(.naturalSize)
                if let size, size.height > 0 { return (true,"\(Int(size.height.rounded()))p") }
                return (true,nil)
            }
            guard url.pathExtension.lowercased() == "movpkg",
                  asset.assetCache?.isPlayableOffline == true else { throw Problem.stream }
            let variants = try await asset.load(.variants)
            guard variants.contains(where:{ $0.videoAttributes != nil }) else { throw Problem.stream }
            return (true,nil)
        }
        return checked ?? (false,nil)
    }

    func start(_ key: PlayKey, episode: Episode? = nil, source: Stream? = nil, server: ViewingServer? = nil, retrying: Bool = false, paused:Bool = false, plan: DownloadPlan? = nil) {
        let id = key.id
        let stored = files.first { $0.id == id }?.server.flatMap(ViewingServer.init(rawValue:))
        let chosen = plan?.server ?? server ?? stored ?? .auto
        if !retrying, let existing = files.first(where: { $0.id == id }), existing.issue == nil {
            notice = existing.path != nil || existing.bookmark != nil
                ? t("Jau atsisiųsta – Failai › Atsisiuntimai", "Already downloaded – Files › Downloads")
                : t("Jau atsisiunčiama – Failai › Atsisiuntimai", "Already downloading – Files › Downloads")
            return
        }
        notice = nil
        if !retrying { forgetTransfer(id) }
        if let episode, episode.number == key.episode { routes[id] = episode }
        let excluded = rejectedURLs[id] ?? []
        files.removeAll { $0.id == id }
        var entry = Download(key: key)
        entry.server = chosen.rawValue
        entry.paused = paused
        entry.quality = plan?.quality
        entry.container = plan?.container
        if let source {
            entry.origin = source.serverLabel
            entry.container = source.hls ? "HLS (.movpkg)" : Self.containerName(source.url)
            if (240...4320).contains(source.rank) { entry.quality = "\(source.rank)p" }
        }
        files.insert(entry, at: 0)
        let token = (Preferences.shared.documents ? "documents-" : "") + UUID().uuidString
        jobs = jobs.filter { $0.value != id }
        jobs[token] = id
        persist()
        workers[id] = Task {
            do {
                let stream: Stream
                if let source {
                    stream = source.selectingFile(plan?.variant, preference: plan?.variant?.height ?? 0)
                } else {
                    var route = episode ?? routes[id]
                    if route == nil {
                        let info = try? await Catalog.shared.details(key.work, force: true)
                        route = info?.episodes.first { $0.number == key.episode }
                        if route == nil, key.work.series ? key.episode > 0 : key.episode == 0 {
                            route = Episode(number:key.episode,pages:[],origin:key.work.listingURL)
                        }
                    }
                    try Task.checkCancellation()
                    guard let route, route.number == key.episode, jobs[token] == id else { throw Problem.stream }
                    routes[id] = route
                    if excluded.isEmpty && !retrying {
                        stream = try await Sources.shared.get(route, work:key.work, server:chosen)
                    } else {
                        stream = try await Resolver.resolve(route,work:key.work,excluding:excluded,server:chosen)
                    }
                }
                try Task.checkCancellation()
                guard jobs[token] == id, chosen == .auto || stream.serverLabel == chosen.label else { throw Problem.stream }
                activeStreams[id] = stream
                if let i = files.firstIndex(where: { $0.id == id }) {
                    files[i].origin = stream.serverLabel
                    files[i].container = stream.hls ? "HLS (.movpkg)" : Self.containerName(stream.url)
                    if !stream.hls && (240...4320).contains(stream.rank) { files[i].quality = "\(stream.rank)p" }
                    persist()
                }
                if files.first(where: { $0.id == id })?.quality == nil {
                    Task { [weak self] in
                        let facts = try? await Deadline.run(2.5) { await Facts.read(stream) }
                        guard let self, self.jobs[token] == id, let quality = facts?.quality,
                            let i = self.files.firstIndex(where: { $0.id == id })
                        else { return }
                        self.files[i].quality = quality
                        self.persist()
                    }
                }
                let task: URLSessionTask
                if stream.hls {
                    let configuration = AVAssetDownloadConfiguration(asset: stream.asset(), title: key.title)
                    task = hls.makeAssetDownloadTask(downloadConfiguration: configuration)
                } else {
                    task = direct.downloadTask(with: stream.request())
                }
                task.priority = URLSessionTask.highPriority
                task.taskDescription = token
                tasks[id] = task
                if files.first(where: { $0.id == id })?.paused == true {
                    persist()
                } else {
                    task.resume()
                    if let i = files.firstIndex(where: { $0.id == id }) { files[i].paused = false }
                }
                if inBackground { transition(background: true) }
            } catch {
                if !Task.isCancelled { receive(token, .failed(Problem.classify(error))) }
            }
            if !Task.isCancelled, jobs[token] == id || jobs.values.contains(id) == false { workers[id] = nil }
        }
    }

    static func cleanTitle(_ input:URL) -> String {
        let name = input.deletingPathExtension().lastPathComponent
        let simple = name.replacingOccurrences(of:#"(?i)[. _-]+(?:bdrip|brrip|bluray|web[-. ]?dl|webrip|[xh]26[45]|[12]080p|720p|2160p)\b.*$"#,with:"",options:.regularExpression)
        guard simple != name || name.filter({ $0 == "." }).count >= 3 else { return name }
        let text = simple.replacingOccurrences(of:"[._]+",with:" ",options:.regularExpression).trimmingCharacters(in:.whitespaces)
        return text.isEmpty ? name : text
    }

    func add(_ input: URL) async throws -> Download {
        let staged = try await Task.detached(priority: .userInitiated) {
            try await LocalVideoImport.stage(input)
        }.value
        let out = staged.url
        let fallback = Self.cleanTitle(input)
        let identity = await Deadline.value(1.2) {
            await ImportCovers.identity(out, fallback:fallback)
        } ?? MediaName(fallback)
        let key = PlayKey(
            work: Work(path: "local/" + out.lastPathComponent, title: identity.display, year:identity.year),
            episode: 0)
        let relative = "Library/Application Support/Video/" + out.lastPathComponent
        var item = Download(key: key, imported: true, path: relative, progress: 1)
        item.playable = staged.playable
        item.container = Self.containerName(out)
        item.bytes = Self.byteSize(out)
        do {
            guard let url = item.url, FileManager.default.isReadableFile(atPath: url.path) else {
                throw LocalVideoImport.Issue.save
            }
            let updated = [item] + files
            try JSONEncoder().encode(updated).write(to: state, options: .atomic)
            files = updated
            Task { _ = await ImportCovers.shared.prepare(key.work,file:out) }
            return item
        } catch {
            try? FileManager.default.removeItem(at: out)
            throw LocalVideoImport.Issue.save
        }
    }

    func delete(_ item: Download, library: Library) throws {
        forgetTransfer(item.id)
        validating.remove(item.id)
        workers.removeValue(forKey: item.id)?.cancel()
        tasks.removeValue(forKey: item.id)?.cancel()
        let movieIndex = item.url.flatMap { MovieIndex($0) }
        if let url = item.url, let converted = CompatibleVideo.existing(url) {
            try? FileManager.default.removeItem(at:converted)
        }
        if item.path != nil, let url = item.url, FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.removeItem(at: url)
        } else if let url = item.url {
            DownloadAccess.release(url)
        }
        movieIndex?.remove()
        jobs = jobs.filter { $0.value != item.id }
        files.removeAll { $0.id == item.id }
        if files.isEmpty { notice = nil }
        ImportCovers.shared.remove(item.key.work)
        library.data.forget(item.id)
        persist()
    }
}
