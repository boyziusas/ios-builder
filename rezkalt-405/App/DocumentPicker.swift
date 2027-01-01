import AVFoundation
import CryptoKit
import SwiftUI
import UIKit
import UniformTypeIdentifiers

enum LocalVideoImport {
  enum Issue: Error { case noAccess, empty, unsupported, noVideo, timeout, noSpace, save }

  struct Staged: Sendable {
    let url: URL
    let playable: Bool
  }

  private static func copy(_ input: URL, to output: URL) throws {
    guard input.isFileURL else { throw Issue.noAccess }
    var problem: NSError?
    var result: Result<Void, Error>?
    let coordinator = NSFileCoordinator(filePresenter: nil)
    coordinator.coordinate(readingItemAt: input, options: [.withoutChanges], error: &problem) { source in
      result = Result {
        let attributes = try source.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard attributes.isRegularFile == true else { throw Issue.noAccess }
        guard attributes.fileSize != 0 else { throw Issue.empty }
        try FileManager.default.copyItem(at: source, to: output)
      }
    }
    if let problem {
      _ = problem
      let attributes = try input.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
      guard attributes.isRegularFile == true else { throw Issue.noAccess }
      guard attributes.fileSize != 0 else { throw Issue.empty }
      try FileManager.default.copyItem(at: input, to: output)
      return
    }
    guard let result else { throw Issue.noAccess }
    do { try result.get() } catch let known as Issue {
      throw known
    } catch {
      if FileManager.default.fileExists(atPath: output.path) { throw error }
      try FileManager.default.copyItem(at: input, to: output)
    }
  }

  static func probe(_ target: URL, seconds: Double = 20) async throws -> Bool {
    try await Deadline.run(seconds) {
      let asset = AVURLAsset(url: target)
      guard try await asset.load(.isPlayable) else { throw Issue.unsupported }
      let tracks = try await asset.loadTracks(withMediaType: .video)
      guard !tracks.isEmpty else { throw Issue.noVideo }
      return true
    }
  }

  static func stage(_ input: URL) async throws -> Staged {
    let suffix = input.pathExtension.lowercased()
    let target = try TransferDelegate.target(suffix.isEmpty ? "mp4" : suffix)
    do {
      let temp = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().path + "/"
      let inbox = URL.documentsDirectory.appendingPathComponent("Inbox").resolvingSymlinksInPath().path + "/"
      let origin = input.resolvingSymlinksInPath().path
      guard !suffix.isEmpty || !input.hasDirectoryPath else { throw Issue.noVideo }
      // The system hands picked files over as private copies in an "…-Inbox" folder.
      // Those are ours to move, and to remove if the import fails.
      let ownCopy = origin.hasPrefix(inbox) || (origin.hasPrefix(temp) && origin.contains("-Inbox/"))
      defer { if ownCopy { try? FileManager.default.removeItem(at: input) } }
      if ownCopy {
        do { try FileManager.default.moveItem(at: input, to: target) }
        catch { try copy(input, to: target) }
      } else {
        try copy(input, to: target)
      }
      if ["mp4", "m4v", "mov"].contains(suffix) {
        do {
          _ = try await probe(target)
        } catch Issue.noVideo { throw Issue.noVideo }
        catch Problem.timeout { throw Issue.timeout }
        catch {
          do { _ = try await CompatibleVideo.export(target) }
          catch CompatibleVideo.Issue.space { throw Issue.noSpace }
          catch { throw Issue.unsupported }
        }
        return Staged(url: target, playable: true)
      }
      // A local, seekable index is built when the file is opened.
      if ["mkv","webm","avi"].contains(suffix) {
        return Staged(url: target, playable: true)
      }
      let playable = (try? await probe(target, seconds: 15)) ?? false
      if !playable, (try? await CompatibleVideo.export(target)) != nil {
        return Staged(url:target,playable:true)
      }
      return Staged(url: target, playable: playable)
    } catch {
      try? FileManager.default.removeItem(at: target)
      if (error as NSError).domain == NSCocoaErrorDomain,
        (error as NSError).code == NSFileWriteOutOfSpaceError { throw Issue.noSpace }
      throw error
    }
  }
}


enum ImportLog {
  private static let queue = DispatchQueue(label:"lt.matas.RezkaLT.importLog",qos:.utility)
  static func write(_ message: String) {
    queue.async {
      let line = ISO8601DateFormatter().string(from: Date()) + " " + message + "\n"
      let url = URL.applicationSupportDirectory.appendingPathComponent("import-events.txt")
      guard let data = line.data(using:.utf8) else { return }
      if let handle = try? FileHandle(forWritingTo:url) {
        defer { try? handle.close() }
        if let n = try? handle.seekToEnd(), n > 262144 { try? handle.truncate(atOffset:0) }
        try? handle.write(contentsOf:data)
      } else {
        try? data.write(to:url,options:.atomic)
      }
    }
  }
}

@MainActor final class ImportPickerCoordinator: NSObject, UIDocumentPickerDelegate {
  static let shared = ImportPickerCoordinator()
  var onPick: (([URL]) -> Void)?
  var onCancel: (() -> Void)?
  private var retained: ImportPickerCoordinator?

  func present() {
    retained = self
    // Some File Providers classify MKV/AVI as generic data. Validate the
    // selected file once, without submitting overlapping UTType filters.
    let types: [UTType] = [.data]
    let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
    picker.delegate = self
    picker.allowsMultipleSelection = true
    picker.shouldShowFileExtensions = true
    guard let top = Self.topViewController() else {
      ImportLog.write("present failed: no top view controller")
      onCancel?(); retained = nil; return
    }
    ImportLog.write("presenting UIDocumentPicker asCopy from " + String(describing: type(of: top)))
    top.present(picker, animated: true) { ImportLog.write("picker presented") }
  }

  private static func topViewController() -> UIViewController? {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    let window = scenes.flatMap(\.windows).first { $0.isKeyWindow } ?? scenes.flatMap(\.windows).first
    var top = window?.rootViewController
    while let presented = top?.presentedViewController { top = presented }
    if let nav = top as? UINavigationController { top = nav.visibleViewController ?? top }
    if let tab = top as? UITabBarController { top = tab.selectedViewController ?? top }
    return top
  }

  nonisolated func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    Task { @MainActor in
      ImportLog.write("didPickDocumentsAt count=" + String(urls.count))
      let callback = onPick; onPick = nil; onCancel = nil; retained = nil
      callback?(urls)
    }
  }
  nonisolated func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    Task { @MainActor in
      ImportLog.write("picker cancelled")
      let callback = onCancel; onPick = nil; onCancel = nil; retained = nil
      callback?()
    }
  }
}

@Observable @MainActor final class ImportCenter {
  var showImports = false
  var picking = false
  var progress: String?
  var pending = [String]()
  var notice: String?
  var autoplay: Download?
  private var jobs: [(URL, Bool)] = []
  private var single = false
  private var doneCount = 0
  private var totalCount = 0

  func presentPicker(transfers: Transfers) {
    showImports = true
    picking = true
    notice = nil
    ImportLog.write("presentPicker requested")
    let coordinator = ImportPickerCoordinator.shared
    coordinator.onPick = { [weak self] urls in
      guard let self else { return }
      self.picking = false
      if urls.isEmpty {
        self.notice = t("Nepasirinktas nė vienas failas.", "No file was selected.")
        ImportLog.write("pick returned empty")
      } else { self.submit(urls, transfers: transfers) }
    }
    coordinator.onCancel = { [weak self] in self?.picking = false }
    coordinator.present()
  }

  func receive(_ result: Result<[URL], Error>, transfers: Transfers) {
    switch result {
    case .success(let urls): submit(urls, transfers: transfers)
    case .failure(let error):
      if (error as NSError).code == NSUserCancelledError { return }
      showImports = true
      notice = error.localizedDescription
    }
  }

  func submit(_ urls: [URL], transfers: Transfers) {
    guard !urls.isEmpty else { return }
    ImportLog.write("submit count=" + String(urls.count))
    showImports = true
    jobs += urls.map { ($0, $0.startAccessingSecurityScopedResource()) }
    pending += urls.map(\.lastPathComponent)
    totalCount += urls.count
    if progress != nil { single = false; return }
    stopAutoplay()
    single = jobs.count == 1
    notice = nil
    progress = t("Importuojama…", "Importing…")
    Task {
      var errors = [String]()
      var imported = [Download]()
      while !jobs.isEmpty {
        let (url, scope) = jobs.removeFirst()
        defer { if scope { url.stopAccessingSecurityScopedResource() } }
        let name = url.lastPathComponent
        progress = t("Importuojama ", "Importing ") + String(doneCount + 1) + "/" + String(totalCount) + " · " + name
        do {
          ImportLog.write("staging")
          let item = try await transfers.add(url)
          ImportLog.write("imported")
          imported.append(item)
        } catch {
          let description: String
          switch error as? LocalVideoImport.Issue {
          case .unsupported: description = t("AVPlayer nepalaiko šio vaizdo formato arba failas pažeistas.", "Unsupported video format or damaged file.")
          case .noVideo: description = t("Faile nėra vaizdo takelio.", "There is no video track in this file.")
          case .timeout: description = t("Per ilgai užtruko vaizdo patikra.", "Video validation timed out.")
          case .noSpace: description = t("Trūksta laisvos vietos.", "Not enough space.")
          case .empty: description = t("Tuščias failas.", "Empty file.")
          case .save: description = t("Nepavyko išsaugoti įrašo.", "Could not save this entry.")
          default: description = t("Failo nepavyko perskaityti. Patikrinkite, ar jis atsisiųstas.", "Cannot read this file. Check that it is downloaded.")
          }
          ImportLog.write("import failed code=" + String((error as NSError).code))
          errors.append(name + " – " + description)
        }
        if let i = pending.firstIndex(of: name) { pending.remove(at: i) }
        doneCount += 1
      }
      progress = nil
      doneCount = 0
      totalCount = 0
      var lines = [String]()
      for item in imported where item.playable == false {
        let kind = item.container ?? t("šis formatas", "this format")
        lines.append(item.key.title + " – " + t("importuota, bet programėlėje negalima groti", "imported, but can't play in the app") + " (" + kind + ")")
      }
      lines += errors
      notice = lines.isEmpty ? nil : lines.joined(separator: "\n")
      if single && showImports && imported.first?.playable != false, let first = imported.first {
        autoplay = first
      }
    }
  }

  func play(_ file: Download, theater: Theater, library: Library) {
    guard showImports, !picking, theater.active == nil, file.playable != false else { return }
    autoplay = nil
    guard let url = file.url, FileManager.default.isReadableFile(atPath: url.path) else {
      notice = file.key.title + " – " + Problem.file.reason
      return
    }
    theater.open(Ticket(key: file.key, episode: nil, source: Stream(url: url)), library: library)
  }

  func stopAutoplay() {
    autoplay = nil
    single = false
  }

  func pick(transfers: Transfers) {
    showImports = true
    picking = true
    let shown = FilePicker.shared.present(types: [.movie, .video, .data], multiple: true) { [weak self] urls in
      guard let self else { return }
      self.picking = false
      self.receive(.success(urls), transfers: transfers)
    }
    if !shown { picking = false }
  }
}

// The system document picker, presented straight from UIKit.
// asCopy gives the app its own copy of each file, so "Open" also works in
// sideloaded builds, where opening a file in place is often refused.
@MainActor
final class FilePicker: NSObject, UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate {
  static let shared = FilePicker()
  private weak var current: UIDocumentPickerViewController?
  private var completion: (([URL]) -> Void)?

  @discardableResult
  func present(types: [UTType], multiple: Bool, complete: @escaping ([URL]) -> Void) -> Bool {
    if let current, current.presentingViewController != nil, !current.isBeingDismissed { return true }
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
    guard var host = scene?.keyWindow?.rootViewController else { return false }
    while let next = host.presentedViewController, !next.isBeingDismissed { host = next }
    let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
    picker.shouldShowFileExtensions = true
    picker.allowsMultipleSelection = multiple
    picker.delegate = self
    completion = complete
    current = picker
    host.present(picker, animated: true) { [weak self, weak picker] in
      picker?.presentationController?.delegate = self
    }
    return true
  }

  private func finish(_ urls: [URL]) {
    let action = completion
    completion = nil
    action?(urls)
  }

  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    finish(urls)
  }

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    finish([])
  }

  func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
    finish([])
  }
}

enum CompatibleVideo {
  static func output(_ url: URL) -> URL {
    // Distinguish files with identical names. A replacement must never inherit an old export.
    let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
    let bytes = values?.fileSize ?? -1
    let modified = values?.contentModificationDate?.timeIntervalSince1970 ?? 0
    let identity = url.standardizedFileURL.path + "|" + String(bytes) + "|" + String(modified)
    let name = SHA256.hash(data: Data(identity.utf8)).map { String(format:"%02x",$0) }.joined()
    return URL.cachesDirectory.appendingPathComponent("Compatible",isDirectory:true)
      .appendingPathComponent(name + ".mp4")
  }

  static func existing(_ original: URL) -> URL? {
    guard !["mkv","webm","avi"].contains(original.pathExtension.lowercased()) else { return nil }
    guard original.isFileURL, !original.hasDirectoryPath else { return nil }
    let file = output(original)
    return FileManager.default.isReadableFile(atPath:file.path) ? file : nil
  }

  static func export(_ input:URL) async throws -> URL {
    if let cached = existing(input) { return cached }
    let out = output(input)
    let folder = out.deletingLastPathComponent()
    let fm = FileManager.default
    try fm.createDirectory(at:folder,withIntermediateDirectories:true)
    let asset = AVURLAsset(url:input)
    let audio = try await asset.loadTracks(withMediaType:.audio)
    let duration = try await asset.load(.duration).seconds
    guard !assetHasBadLength(duration), try await asset.load(.isExportable) else { throw Issue.codec }
    let compatible = AVAssetExportSession.exportPresets(compatibleWith:asset)
    for preset in [AVAssetExportPresetPassthrough, AVAssetExportPresetHighestQuality, AVAssetExportPreset1280x720].filter({ compatible.contains($0) }) {
      try Task.checkCancellation()
      let tmp = folder.appendingPathComponent(UUID().uuidString + ".mp4")
      defer { try? fm.removeItem(at:tmp) }
      guard let session = AVAssetExportSession(asset:asset,presetName:preset),
        session.supportedFileTypes.contains(.mp4) else { continue }
      session.shouldOptimizeForNetworkUse = true
      do {
        try await session.export(to:tmp,as:.mp4)
        try Task.checkCancellation()
        _ = try await LocalVideoImport.probe(tmp)
        let result = AVURLAsset(url:tmp)
        let length = try await result.load(.duration).seconds
        let tracks = try await result.loadTracks(withMediaType:.audio)
        guard abs(length-duration) < 2, audio.isEmpty || !tracks.isEmpty else { continue }
        if let cached = existing(input) { return cached }
        try fm.moveItem(at:tmp,to:out)
        return out
      } catch {
        try Task.checkCancellation()
        let err = error as NSError
        if err.domain == NSCocoaErrorDomain && err.code == NSFileWriteOutOfSpaceError ||
            err.domain == AVFoundationErrorDomain && err.code == AVError.diskFull.rawValue { throw Issue.space }
      }
    }
    throw Issue.codec
  }
  enum Issue: Error { case codec, space }
  private static func assetHasBadLength(_ seconds:Double) -> Bool { !seconds.isFinite || seconds <= 0 }
}

extension Playback {
  func recoverLocal(airPlay: Bool = false) {
    guard let file = source?.url, file.isFileURL, !repairTried, file.pathExtension != "movpkg" else {
      theater?.reject(self,reason:.codec)
      return
    }
    repairTried = true
    localRelay = false
    relayTask?.cancel()
    relay?.close()
    relay = nil
    watchdog?.cancel()
    loading = true
    let token = UUID()
    serial = token
    let container = ["mkv","webm","avi"].contains(file.pathExtension.lowercased())
    // The outer deadline also covers cancellation, AVFoundation and the local listener.
    armDeadline(seconds:container ? 56 : 52)
    // Show indexing only when a scan is actually needed.
    indexing = nil
    let report: @Sendable (Double) -> Void = { [weak self] value in
      Task { @MainActor [weak self] in
        guard let self, self.serial == token, !self.closed else { return }
        self.indexing = max(self.indexing ?? 0,value)
      }
    }
    repairTask = Task { [weak self] in
      do {
        if container {
          let movie: VirtualMovie
          do {
            movie = try await Deadline.run(46) {
              let worker = Task.detached(priority:.userInitiated) { try MatroskaRemux.index(file,progress:report) }
              return try await withTaskCancellationHandler(operation:{ try await worker.value },onCancel:{ worker.cancel() })
            }
          } catch {
            try Task.checkCancellation()
            if (error as? Problem) == .timeout { throw Problem.indexTimeout }
            guard (try? await LocalVideoImport.probe(file,seconds:4)) == true else { throw CompatibleVideo.Issue.codec }
            guard !Task.isCancelled, let self, self.serial == token, !self.closed else { return }
            self.indexing = nil
            self.armDeadline(seconds:16)
            self.install(Stream(url:file),position:self.lastKnown,autoplay:true)
            return
          }
          try Task.checkCancellation()
          guard let self, self.serial == token, !self.closed else { return }
          if movie.duration > 0 { self.duration = movie.duration }
          let server = try CaptionServer(source:Stream(url:file), cues:[], duration:movie.duration, virtual:movie)
          do {
            // The route may have changed during indexing.
            let toTV = self.external || airPlay
            let url = try await Deadline.run(4) { try await server.open(localOnly:!toTV) }
            guard !Task.isCancelled, self.serial == token, !self.closed else { server.close(); return }
            self.containerServer?.close()
            self.containerServer = server
            self.virtualMovie = movie
            self.localRelay = false
            self.indexing = 1
            let stream = Stream(url:url)
            self.containerStream = stream
            if self.external, url.host == "127.0.0.1" {
              self.armDeadline(seconds:18)
              self.prepareRelay()
            } else {
              // Local playback from a materialized temp file, not
              // localhost HTTP and not the resource loader: both
              // served every byte yet AVPlayerItem stayed unknown
              // (autoplay stall, simulator run 12). containerStream
              // keeps the HTTP URL for the AirPlay relay/embedded
              // source. First materialization of a multi-GB movie
              // is a streaming copy, so the deadline covers it;
              // the fingerprint cache makes later plays instant.
              self.armDeadline(seconds:240)
              let local: Stream
              if let file = try? await VirtualMovieFile.materialize(movie) {
                local = Stream(url: file)
              } else {
                local = Stream(url: VirtualMovieLoader.register(movie))
              }
              guard !Task.isCancelled, self.serial == token, !self.closed else { return }
              self.armDeadline(seconds:18)
              self.install(local,position:self.lastKnown,autoplay:self.wantsPlayback)
            }
            return
          } catch { server.close(); throw error }
        }
        try Task.checkCancellation()
        let repaired = try await Deadline.run(45) { try await CompatibleVideo.export(file) }
        guard !Task.isCancelled, let self, self.serial == token, !self.closed else { return }
        let stream = Stream(url:repaired)
        self.source = stream
        self.armDeadline(seconds:45)
        self.install(stream,position:self.lastKnown,autoplay:true)
      } catch {
        guard !Task.isCancelled, let self, self.serial == token, !self.closed else { return }
        let reason:Problem = (error as? Problem) == .indexTimeout ? .indexTimeout :
          ((error as? CompatibleVideo.Issue) == .space ? .noSpace : .codec)
        self.theater?.reject(self,reason:reason)
      }
    }
  }
}
