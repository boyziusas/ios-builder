import Foundation
import Observation

@MainActor
@Observable
final class Preferences {
    static let shared = Preferences()
    var language: String { didSet { store.set(language, forKey: "language") } }
    var mode: String { didSet { store.set(mode, forKey: "mode") } }
    var subtitles: SubtitleMode { didSet { store.set(subtitles.rawValue, forKey: "subtitles") } }
    var volume: Double { didSet { store.set(volume, forKey: "volume") } }
    var preservePitch: Bool { didSet { store.set(preservePitch, forKey: "pitch") } }

    var safeZone: Bool { didSet { store.set(safeZone, forKey: "safeZone") } }
    var landscape: Bool { didSet { store.set(landscape, forKey: "landscape") } }
    var nextEpisode: Bool { didSet { store.set(nextEpisode, forKey: "nextEpisode") } }
    var history: Bool { didSet { store.set(history, forKey: "history") } }
    var showVotes: Bool { didSet { store.set(showVotes, forKey: "showVotes") } }
    var originalTitles: Bool { didSet { store.set(originalTitles, forKey: "originalTitles") } }
    var quality: Int { didSet { store.set(quality, forKey: "quality") } }
    var startup: Int { didSet { store.set(startup, forKey: "startup") } }
    var shareTitle: Bool { didSet { store.set(shareTitle, forKey: "shareTitle") } }
    var background: Bool { didSet { store.set(background, forKey: "background") } }
    var documents: Bool { didSet { store.set(documents, forKey: "documents") } }
    var server: ViewingServer { didSet { store.set(server.rawValue, forKey: "server") } }
    var captionStyle: Int { didSet { store.set(captionStyle, forKey: "captionStyle") } }
    private let store: UserDefaults

    init(store: UserDefaults = .standard) {
        self.store = store
        let d = store
        language = d.string(forKey: "language") == "en" ? "en" : "lt"
        let theme = d.string(forKey: "mode") ?? "dark"
        mode = ["light", "dark", "system"].contains(theme) ? theme : "system"
        safeZone = d.bool(forKey: "safeZone")
        landscape = d.object(forKey: "landscape") as? Bool ?? true
        nextEpisode = d.object(forKey: "nextEpisode") as? Bool ?? true
        history = d.object(forKey: "history") as? Bool ?? true
        showVotes = d.object(forKey: "showVotes") as? Bool ?? true
        originalTitles = d.bool(forKey: "originalTitles")
        quality = QualityPolicy.valid(d.object(forKey:"quality") as? Int ?? QualityPolicy.ask)
        startup = min(3, max(0, d.integer(forKey: "startup")))
        shareTitle = d.bool(forKey: "shareTitle")
        background = d.object(forKey: "background") as? Bool ?? true
        documents = d.bool(forKey: "documents")
        server = ViewingServer(rawValue: d.string(forKey: "server") ?? "") ?? .auto
        subtitles = SubtitleMode(rawValue: d.string(forKey: "subtitles") ?? "") ?? .off
        let storedVolume = d.object(forKey: "volume") as? Double ?? 1
        volume = storedVolume.isFinite ? min(1, max(0, storedVolume)) : 1
        preservePitch = d.object(forKey: "pitch") as? Bool ?? true
        captionStyle = min(3, max(0, d.integer(forKey: "captionStyle")))
    }

}

@MainActor
@Observable
final class Library {
    var data: CollectionData {
        didSet {
            if let bytes = try? JSONEncoder().encode(data) { store.set(bytes, forKey: "collection") }
        }
    }

    private let store: UserDefaults

    init(store: UserDefaults = .standard) {
        self.store = store
        data =
            store.data(forKey: "collection").flatMap { try? JSONDecoder().decode(CollectionData.self, from: $0) }
            ?? CollectionData()
    }

    func position(_ key: PlayKey) -> Double {
        // The latest season is selected in Details. Once an episode is
        // selected, another episode's time is never a valid starting point.
        data.exactResume(key)
    }
}
