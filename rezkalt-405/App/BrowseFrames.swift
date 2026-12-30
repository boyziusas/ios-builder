import SwiftUI
import UIKit
import QuartzCore

// Present decoded posters a few at a time at the display's UI update phase.
// The OS controls the actual cadence. Never drive video with a UI timer.
@MainActor final class BrowseFrames {
  static let shared = BrowseFrames()
  private weak var link:UIUpdateLink?
  private var watchdog:Task<Void,Never>?
  private var waiting:[CheckedContinuation<Void,Never>] = []

  func attach(_ next:UIUpdateLink) {
    if let old = link, old !== next { detach(old) }
    link = next
    next.requiresContinuousUpdates = false
    next.isEnabled = true
  }
  func detach(_ old:UIUpdateLink) {
    old.requiresContinuousUpdates = false
    old.isEnabled = false
    guard link === old else { return }
    link = nil
    flush(waiting.count)
  }
  func nextFrame() async {
    guard !Task.isCancelled, let link, link.isEnabled else { return }
    await withCheckedContinuation { ticket in
      waiting.append(ticket)
      guard waiting.count == 1 else { return }
      link.requiresContinuousUpdates = true
      // An offscreen host may not receive another frame during a navigation.
      watchdog = Task { [weak self] in
        do { try await Task.sleep(for:.milliseconds(180)) } catch { return }
        guard let self else { return }
        self.flush(self.waiting.count)
      }
    }
  }
  func flush(_ count:Int = 3) {
    guard !waiting.isEmpty else { return }
    let take = min(count,waiting.count)
    let ready = waiting.prefix(take)
    waiting.removeFirst(take)
    if waiting.isEmpty {
      watchdog?.cancel()
      watchdog = nil
      link?.requiresContinuousUpdates = false
    }
    for ticket in ready { ticket.resume() }
  }
}

struct BrowseDisplay: UIViewRepresentable {
  let active:Bool
  final class Host:UIView {
    var active = false
    private var updates:UIUpdateLink?
    override func didMoveToWindow() {
      super.didMoveToWindow()
      configure()
    }
    func configure() {
      guard active, let scene = window?.windowScene else {
        if let updates { BrowseFrames.shared.detach(updates) }
        updates = nil
        return
      }
      let link = updates ?? UIUpdateLink(view:self) { _,_ in BrowseFrames.shared.flush() }
      let ceiling = Float(min(120,scene.screen.maximumFramesPerSecond))
      link.preferredFrameRateRange = ceiling > 60
        ? CAFrameRateRange(minimum:60,maximum:ceiling,preferred:ceiling)
        : .default
      if updates == nil {
        updates = link
        BrowseFrames.shared.attach(link)
      }
    }
  }
  func makeUIView(context:Context) -> Host {
    let host = Host()
    host.isUserInteractionEnabled = false
    host.accessibilityElementsHidden = true
    return host
  }
  func updateUIView(_ host:Host,context:Context) {
    host.active = active
    host.configure()
  }
  static func dismantleUIView(_ host:Host,coordinator:()) {
    host.active = false
    host.configure()
  }
}
