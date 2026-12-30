import AVKit
import SwiftUI
import UniformTypeIdentifiers

struct VideoLayer: UIViewRepresentable {
  let player: AVPlayer
  @Binding var pipRequest: Bool
  var fill = false
  final class Host: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
  }
  final class Coordinator: NSObject, AVPictureInPictureControllerDelegate {
    var pip: AVPictureInPictureController?
    func pictureInPictureController(
      _ controller: AVPictureInPictureController,
      restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler:
        @escaping (Bool) -> Void
    ) { completionHandler(true) }
  }
  func makeCoordinator() -> Coordinator { Coordinator() }
  func makeUIView(context: Context) -> Host {
    let host = Host()
    host.backgroundColor = .black
    host.playerLayer.player = player
    host.playerLayer.videoGravity = fill ? .resizeAspectFill : .resizeAspect
    if AVPictureInPictureController.isPictureInPictureSupported() {
      let pip = AVPictureInPictureController(playerLayer: host.playerLayer)
      pip?.delegate = context.coordinator
      pip?.canStartPictureInPictureAutomaticallyFromInline = true
      context.coordinator.pip = pip
    }
    return host
  }
  func updateUIView(_ host: Host, context: Context) {
    if host.playerLayer.player !== player { host.playerLayer.player = player }
    host.playerLayer.videoGravity = fill ? .resizeAspectFill : .resizeAspect
    if pipRequest {
      DispatchQueue.main.async { pipRequest = false }
      if let pip = context.coordinator.pip, !pip.isPictureInPictureActive {
        pip.startPictureInPicture()
      }
    }
  }
}

struct RoutePickerView: UIViewRepresentable {
  func makeUIView(context: Context) -> AVRoutePickerView {
    let picker = AVRoutePickerView()
    picker.tintColor = .white
    picker.activeTintColor = .white
    picker.prioritizesVideoDevices = true
    return picker
  }
  func updateUIView(_ picker: AVRoutePickerView, context: Context) {
    picker.activeTintColor = .white
  }
}

