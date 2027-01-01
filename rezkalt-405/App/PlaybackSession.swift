import AVFoundation
import MediaPlayer
import UIKit

@MainActor
final class PlaybackSession {
  static let shared = PlaybackSession()
  private weak var current: Playback?
  private var registrations = [(MPRemoteCommand, Any)]()
  private var track: String?

  func start(_ playback: Playback) {
    if current !== playback {
      clear()
      current = playback
      let remote = MPRemoteCommandCenter.shared()
      remote.skipBackwardCommand.preferredIntervals = [10]
      remote.skipForwardCommand.preferredIntervals = [10]
      register(remote.playCommand, .play)
      register(remote.pauseCommand, .pause)
      register(remote.togglePlayPauseCommand, .toggle)
      register(remote.skipForwardCommand, .skip(10))
      register(remote.skipBackwardCommand, .skip(-10))
      register(remote.changePlaybackPositionCommand, .position(0))
    }
    publish(playback)
    let work = playback.ticket.key.work
    if let url = ImportCovers.shared.url(for:work) { coverDidChange(work,url:url) }
  }

  func coverDidChange(_ work:Work,url:URL) {
    guard let playback = current, playback.ticket.key.work.id == work.id else { return }
    let key = playback.ticket.key.id
    Task { [weak playback] in
      guard let bytes = await Images.shared.metadata(url), let playback,
        self.current === playback, !playback.closed, playback.ticket.key.id == key,
        ImportCovers.shared.url(for:work) == url else { return }
      self.setArtwork(bytes,for:playback,confirmedPoster:url == ImportCovers.location(work,poster:true))
    }
  }

  private func register(_ command: MPRemoteCommand, _ action: Action) {
    command.isEnabled = true
    let token = Self.listen(command, action, owner: current?.id)
    registrations.append((command, token))
  }

  enum Action: Sendable { case play, pause, toggle, skip(Double), position(Double) }

  nonisolated private static func listen(_ command: MPRemoteCommand, _ action: Action, owner: UUID?) -> Any {
    command.addTarget { event in
      let request: Action
      if case .position = action {
        guard let change = event as? MPChangePlaybackPositionCommandEvent,
              change.positionTime.isFinite else { return .commandFailed }
        request = .position(change.positionTime)
      } else {
        request = action
      }
      Task { @MainActor in PlaybackSession.shared.handle(request, owner: owner) }
      return .success
    }
  }

  func handle(_ action: Action, owner: UUID?) {
    guard let item = current, item.id == owner, !item.closed else { return }
    switch action {
    case .play:
      item.wantsPlayback = true
      if item.player.timeControlStatus == .paused { item.toggle() }
    case .pause:
      // Remote pause is user intent: without clearing wantsPlayback the
      // seek completion / watchdog resumed playback right after pausing.
      item.wantsPlayback = false
      item.player.pause()
      item.save()
    case .toggle: item.toggle()
    case .skip(let seconds): item.skip(seconds)
    case .position(let seconds): item.seek(to: seconds, toleranceSeconds: 0.25)
    }
    publish(item)
  }

  func setArtwork(_ data: Data, for playback: Playback, confirmedPoster: Bool = false) {
    guard !playback.closed, let image = UIImage(data: data) else { return }
    if playback.coverKey == playback.ticket.key.id, playback.coverBytes == data { playback.refreshPresentation(); return }
    if !confirmedPoster, playback.coverKey == playback.ticket.key.id, let old = playback.coverBytes,
       let existing = UIImage(data: old),
       existing.size.width * existing.size.height > image.size.width * image.size.height * 1.2 {
      return
    }
    playback.coverKey = playback.ticket.key.id
    playback.coverBytes = data
    playback.coverImage = image
    let edge = min(2048,max(image.size.width,image.size.height))
    guard edge > 0 else { return }
    let size = CGSize(width:edge,height:edge)
    // Keep the entire cover inside iOS's square crop. Prepare this once per
    // title instead of repeatedly resampling an already reduced lock-screen icon.
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    format.opaque = true
    let tiny = UIGraphicsImageRenderer(size:CGSize(width:12,height:12),format:format).image { _ in
      image.draw(in:CGRect(x:0,y:0,width:12,height:12))
    }
    let square = UIGraphicsImageRenderer(size:size,format:format).image { context in
      let bounds = CGRect(origin:.zero,size:size)
      context.cgContext.interpolationQuality = .high
      tiny.draw(in:bounds)
      UIColor.black.withAlphaComponent(0.55).setFill()
      context.fill(bounds)
      let ratio = min(edge/image.size.width,edge/image.size.height)
      let w = image.size.width * ratio, h = image.size.height * ratio
      image.draw(in:CGRect(x:(edge-w)/2,y:(edge-h)/2,width:w,height:h))
    }
    playback.coverArt = MPMediaItemArtwork(boundsSize:size) { requested in
      guard requested.width > 0, requested.height > 0, requested.width.isFinite, requested.height.isFinite,
            max(requested.width,requested.height) < edge else { return square }
      let f = UIGraphicsImageRendererFormat()
      f.scale = min(3,edge / max(requested.width,requested.height))
      f.opaque = true
      return UIGraphicsImageRenderer(size:requested,format:f).image { ctx in
        ctx.cgContext.interpolationQuality = .high
        square.draw(in:CGRect(origin:.zero,size:requested))
      }
    }
    playback.refreshPresentation()
  }

  func publish(_ playback: Playback) {
    guard !playback.closed, let item = playback.player.currentItem else { return }
    let key = playback.ticket.key
    var identity:[String:Any] = [
      MPMediaItemPropertyTitle: playback.playbackTitle,
      MPMediaItemPropertyArtist: playback.audioLabel,
      MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.video.rawValue,
      MPNowPlayingInfoPropertyExternalContentIdentifier: key.id
    ]
    if playback.coverKey == key.id, let artwork = playback.coverArt { identity[MPMediaItemPropertyArtwork] = artwork }
    let before = item.nowPlayingInfo
    if before?[MPMediaItemPropertyTitle] as? String != playback.playbackTitle ||
       before?[MPMediaItemPropertyArtist] as? String != playback.audioLabel ||
       before?[MPNowPlayingInfoPropertyExternalContentIdentifier] as? String != key.id ||
       (before?[MPMediaItemPropertyArtwork] as? MPMediaItemArtwork) !== (identity[MPMediaItemPropertyArtwork] as? MPMediaItemArtwork) {
      item.nowPlayingInfo = identity
    }
    guard current === playback else { return }
    // Publish even before the (receiver) item is ready: known duration
    // and position keep lock-screen/AirPlay timeline populated.
    let itemTime = item.currentTime().seconds
    let now = playback.seeking || item.status != .readyToPlay || !itemTime.isFinite
      ? playback.position : itemTime
    let clock = TransportTime(time: now, duration: item.duration.seconds, remembered: playback.duration)
    let running = playback.player.timeControlStatus == .playing
    let center = MPNowPlayingInfoCenter.default()
    var fields = identity
    fields[MPNowPlayingInfoPropertyElapsedPlaybackTime] = clock.elapsed
    fields[MPNowPlayingInfoPropertyDefaultPlaybackRate] = playback.speed
    fields[MPNowPlayingInfoPropertyPlaybackRate] = running ? playback.player.rate : Float.zero
    if let duration = clock.length { fields[MPMediaItemPropertyPlaybackDuration] = duration }
    MPRemoteCommandCenter.shared().changePlaybackPositionCommand.isEnabled = clock.length != nil
    track = key.id
    center.nowPlayingInfo = fields
  }

  func stop(_ playback: Playback) {
    if current === playback { clear() }
  }

  private func clear() {
    for (command, token) in registrations {
      command.removeTarget(token)
      command.isEnabled = false
    }
    registrations.removeAll()
    if track != nil { MPNowPlayingInfoCenter.default().nowPlayingInfo = nil }
    track = nil
    current = nil
  }
}
