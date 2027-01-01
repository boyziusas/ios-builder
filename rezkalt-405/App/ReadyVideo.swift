import AVFoundation
import Foundation

@MainActor
final class ReadyVideo {
  static let shared = ReadyVideo()
  private var id: String?
  private var stream: Stream?
  private var player: AVPlayer?
  private var watch: NSKeyValueObservation?
  private var expiry: Task<Void, Never>?
  private var created = Date.distantPast

  static func item(for stream: Stream, resolution: Int) -> AVPlayerItem {
    if stream.url.isFileURL { return AVPlayerItem(url:stream.url) }
    if let asset = VirtualMovieLoader.asset(for: stream.url) {
      return AVPlayerItem(asset: asset)
    }
    let item = AVPlayerItem(asset: stream.asset())
    item.preferredPeakBitRate = 0
    item.preferredMaximumResolution = .zero
    item.preferredPeakBitRateForExpensiveNetworks = 0
    item.preferredMaximumResolutionForExpensiveNetworks = .zero
    item.startsOnFirstEligibleVariant = false
    item.variantPreferences = [.scalabilityToLosslessAudio]
    item.appliesPerFrameHDRDisplayMetadata = true
    item.audioTimePitchAlgorithm = Preferences.shared.preservePitch ? .spectral : .varispeed
    return item
  }

  static func preferred(_ original: Stream) -> Stream {
    guard let file = CompatibleVideo.existing(original.url) else { return original }
    var selected = original
    selected.url = file
    return selected
  }

  func prepare(_ original: Stream, for key: PlayKey) {
    let candidate = Self.preferred(original)
    guard !Task.isCancelled, !ProcessInfo.processInfo.isLowPowerModeEnabled else { return }
    if id == key.id && stream == candidate { return }
    discard()
    let item = Self.item(for: candidate, resolution: 0)
    let preview = AVPlayer()
    preview.isMuted = true
    preview.automaticallyWaitsToMinimizeStalling = false
    preview.allowsExternalPlayback = false
    preview.appliesMediaSelectionCriteriaAutomatically = true
    item.preferredForwardBufferDuration = 1.5
    id = key.id
    stream = candidate
    player = preview
    created = Date()
    preview.replaceCurrentItem(with: item)
    watch = item.observe(\.status, options: [.initial, .new]) { [weak self, weak preview] _, _ in
      Task { @MainActor in
        guard let self, let preview, self.player === preview else { return }
        guard preview.currentItem?.status != .failed, preview.status != .failed else {
          self.discard()
          return
        }
        guard preview.status == .readyToPlay, preview.currentItem?.status == .readyToPlay,
          preview.rate == 0, self.watch != nil else { return }
        self.watch?.invalidate()
        self.watch = nil
        preview.preroll(atRate: 1) { _ in }
      }
    }
    expiry = Task { [weak self, weak preview] in
      do { try await Task.sleep(for: .seconds(60)) } catch { return }
      guard let self, self.player === preview else { return }
      self.discard()
    }
  }

  func take(_ candidate: Stream?, for key: PlayKey) -> AVPlayer? {
    guard let candidate, stream == candidate, id == key.id, let player,
      let item = player.currentItem, player.status != .failed, item.status != .failed,
      Date().timeIntervalSince(created) < 60
    else {
      discard()
      return nil
    }
    releaseReferences()
    player.cancelPendingPrerolls()
    item.preferredForwardBufferDuration = 0
    player.isMuted = false
    return player
  }

  func discard(_ key: PlayKey? = nil) {
    if let key, key.id != id { return }
    let old = player
    releaseReferences()
    old?.cancelPendingPrerolls()
    old?.replaceCurrentItem(with: nil)
  }

  private func releaseReferences() {
    expiry?.cancel()
    expiry = nil
    watch?.invalidate()
    watch = nil
    id = nil
    stream = nil
    player = nil
  }
}
