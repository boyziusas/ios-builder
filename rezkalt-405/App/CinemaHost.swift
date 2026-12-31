import SwiftUI
import AVKit
import MediaPlayer

/// One presentation per Playback. Never present AVKit on top of another
/// full-screen AVKit controller during route changes or subtitle reloads.
struct CinemaHost: UIViewControllerRepresentable {
    let theater: Theater
    let playback: Playback?

    func makeUIViewController(context: Context) -> Presenter { Presenter() }
    func updateUIViewController(_ host: Presenter, context: Context) {
        host.render(playback, theater: theater)
    }
    static func dismantleUIViewController(_ host: Presenter, coordinator: ()) { host.releaseMovie() }

    @MainActor
    final class Presenter: UIViewController, @preconcurrency AVPlayerViewControllerDelegate, UIPopoverPresentationControllerDelegate {
        private var current: Playback?
        private var stage: MovieStage?
        private var request: Task<Void,Never>?
        private var nativeVideo: AVPlayerViewController?
        private var nativeCaption: UIHostingController<NativeCaptions>?
        private var handoff = PiPHandoff()
        private weak var movieRoot: UIViewController?
        private var restoration: Task<Void,Never>?
        private var monitor: Task<Void,Never>?
        private var rotation: PlaybackRotation?

        func render(_ playback: Playback?, theater: Theater) {
            guard current !== playback else { return }
            releaseMovie()
            current = playback
            guard let playback else { return }
            request = Task { [weak self,weak playback,weak theater] in
                var attempts = 0
                while !Task.isCancelled {
                    guard let self, let playback, self.current === playback, !playback.closed else { return }
                    if let window = self.view.window, let root = window.rootViewController,
                       window.windowScene?.activationState == .foregroundActive {
                        if root.presentedViewController == nil && root.transitionCoordinator == nil {
                            self.movieRoot = root
                            self.rotation = PlaybackRotation(root:root)
                            if (UserDefaults.standard.object(forKey:"localAppleControls4") as? Bool) ?? true {
                                self.presentNative(playback,from:root)
                            } else {
                                let stage = MovieStage(movie:playback)
                                self.stage = stage
                                stage.video.delegate = self
                                root.present(stage,animated:false) { [weak self,weak stage] in
                                    guard let self, let stage, self.stage === stage else { return }
                                    self.rotation?.enter(stage)
                                }
                            }
                            return
                        }
                        attempts += 1
                        if attempts > 200 { theater?.reject(playback,reason:.unavailable); return }
                    }
                    do { try await Task.sleep(for:.milliseconds(50)) } catch { return }
                }
            }
        }

        // The native AVKit controller itself is the modal presentation. Its own
        // transient close button dismisses that controller, not an embedded child.
        private func presentNative(_ movie:Playback,from root:UIViewController) {
            let video = AVPlayerViewController()
            video.modalPresentationStyle = .fullScreen
            video.overrideUserInterfaceStyle = .dark
            video.delegate = self
            video.updatesNowPlayingInfoCenter = false
            video.allowsPictureInPicturePlayback = true
            video.canStartPictureInPictureAutomaticallyFromInline = true
            video.entersFullScreenWhenPlaybackBegins = false
            video.exitsFullScreenWhenPlaybackEnds = false
            video.showsPlaybackControls = true
            video.videoGravity = Preferences.shared.safeZone ? .resizeAspect : .resizeAspectFill
            video.player = movie.player
            nativeVideo = video
            root.present(video,animated:false) { [weak self,weak video,weak movie] in
                guard let self, let video, let movie, self.nativeVideo === video else { return }
                if let overlay = video.contentOverlayView {
                    let host = UIHostingController(rootView:NativeCaptions(movie:movie))
                    host.view.backgroundColor = .clear
                    host.view.isUserInteractionEnabled = false
                    video.addChild(host)
                    host.view.translatesAutoresizingMaskIntoConstraints = false
                    overlay.addSubview(host.view)
                    NSLayoutConstraint.activate([
                        host.view.topAnchor.constraint(equalTo:overlay.topAnchor),
                        host.view.bottomAnchor.constraint(equalTo:overlay.bottomAnchor),
                        host.view.leadingAnchor.constraint(equalTo:overlay.leadingAnchor),
                        host.view.trailingAnchor.constraint(equalTo:overlay.trailingAnchor)
                    ])
                    host.didMove(toParent:video)
                    self.nativeCaption = host
                }
                if !movie.ticket.trailer {
                    let tap = UITapGestureRecognizer(target:self,action:#selector(nativeTwoFinger))
                    tap.numberOfTouchesRequired = 2
                    tap.cancelsTouchesInView = false
                    let hold = UILongPressGestureRecognizer(target:self,action:#selector(nativeTwoFingerAudio(_:)))
                    hold.numberOfTouchesRequired = 2
                    hold.minimumPressDuration = 0.45
                    hold.cancelsTouchesInView = false
                    tap.require(toFail:hold)
                    video.view.addGestureRecognizer(tap)
                    video.view.addGestureRecognizer(hold)
                }
                self.rotation?.enter(video)
                self.monitor = Task { [weak self,weak video,weak movie] in
                    while !Task.isCancelled {
                        do { try await Task.sleep(for:.milliseconds(220)) } catch { return }
                        guard let self, let video, let movie, self.nativeVideo === video,
                              self.current === movie, !movie.closed else { return }
                        let scene = self.movieRoot?.viewIfLoaded?.window?.windowScene ?? video.viewIfLoaded?.window?.windowScene
                        if self.handoff.shouldClose(detached: video.presentingViewController == nil,
                            foreground: scene?.activationState == .foregroundActive,
                            transitioning: video.isBeingPresented || video.isBeingDismissed || video.transitionCoordinator != nil,
                            now: Date(), external: movie.external) {
                            movie.close()
                            return
                        }
                    }
                }
            }
        }
        private func owns(_ video: AVPlayerViewController) -> Bool {
            nativeVideo === video || stage?.video === video
        }
        func playerViewControllerShouldAutomaticallyDismissAtPictureInPictureStart(_ video: AVPlayerViewController) -> Bool {
            !owns(video)
        }
        func playerViewControllerWillStartPictureInPicture(_ video: AVPlayerViewController) {
            if owns(video) { handoff.start() }
        }
        func playerViewControllerDidStartPictureInPicture(_ video: AVPlayerViewController) {
            if owns(video) { handoff.start() }
        }
        func playerViewController(_ video: AVPlayerViewController, failedToStartPictureInPictureWithError error: Error) {
            if owns(video) { handoff.stop() }
        }
        func playerViewController(_ video: AVPlayerViewController,
              restoreUserInterfaceForPictureInPictureStopWithCompletionHandler complete: @escaping @Sendable (Bool) -> Void) {
            guard owns(video), let movie = current, !movie.closed else { complete(false); return }
            restoration?.cancel()
            handoff.beginRestore()
            restoration = Task { @MainActor [weak self,weak video,weak movie] in
                var restored = false
                defer {
                    if !Task.isCancelled { self?.handoff.finishRestore() }
                    complete(restored)
                }
                for _ in 0..<60 {
                    guard !Task.isCancelled, let self, let video, self.owns(video),
                          let movie, self.current === movie, !movie.closed, let root = self.movieRoot else { return }
                    let screen: UIViewController = self.stage.map { $0 as UIViewController } ?? video
                    let scene = screen.viewIfLoaded?.window?.windowScene ?? root.viewIfLoaded?.window?.windowScene
                    if scene?.activationState != .background, !screen.isBeingDismissed, !screen.isBeingPresented,
                       screen.transitionCoordinator == nil, root.transitionCoordinator == nil {
                        if video.player !== movie.player { video.player = movie.player }
                        if screen.presentingViewController != nil, screen.viewIfLoaded?.window != nil {
                            self.rotation?.enter(screen)
                            movie.refreshPresentation()
                            restored = true
                            return
                        }
                        if screen.presentingViewController == nil, root.presentedViewController == nil,
                           root.viewIfLoaded?.window != nil { root.present(screen,animated:false) }
                    }
                    do { try await Task.sleep(for:.milliseconds(50)) } catch { return }
                }
            }
        }
        func playerViewControllerDidStopPictureInPicture(_ video: AVPlayerViewController) {
            guard owns(video) else { return }
            handoff.stop()
            current?.refreshPresentation()
        }
        @objc private func nativeTwoFinger() { nativeMenu(.subtitles) }
        @objc private func nativeTwoFingerAudio(_ press:UILongPressGestureRecognizer) {
            if press.state == .began { nativeMenu(.audio) }
        }
        private func nativeMenu(_ focus:CaptionFocus) {
            guard let video = nativeVideo, let movie = current, !movie.closed, video.presentedViewController == nil else { return }
            let sheet = UIHostingController(rootView:CaptionMenu(movie:movie,focus:focus))
            sheet.modalPresentationStyle = .popover
            sheet.overrideUserInterfaceStyle = .dark
            sheet.view.backgroundColor = .clear
            let bounds = video.view.safeAreaLayoutGuide.layoutFrame
            let rows = focus == .audio ? max(1,movie.voiceLabels.count) : 2 + movie.native.count + movie.available.count
            sheet.preferredContentSize = CGSize(width:min(300,max(200,bounds.width-32)),
                height:min(CGFloat(76+46*rows),min(326,max(132,bounds.height-98))))
            if let pop = sheet.popoverPresentationController {
                pop.delegate = self
                pop.sourceView = video.view
                pop.sourceRect = CGRect(x:bounds.maxX-32,y:bounds.maxY-44,width:2,height:2)
                pop.permittedArrowDirections = [.down,.right]
            }
            video.present(sheet,animated:true)
        }
        nonisolated func adaptivePresentationStyle(for controller:UIPresentationController) -> UIModalPresentationStyle { .none }
        nonisolated func adaptivePresentationStyle(for controller:UIPresentationController,traitCollection:UITraitCollection) -> UIModalPresentationStyle { .none }

        func releaseMovie() {
            monitor?.cancel()
            monitor = nil
            let old = nativeVideo
            nativeVideo = nil
            restoration?.cancel()
            restoration = nil
            movieRoot = nil
            handoff = PiPHandoff()
            nativeCaption?.willMove(toParent:nil)
            nativeCaption?.view.removeFromSuperview()
            nativeCaption?.removeFromParent()
            nativeCaption = nil
            old?.delegate = nil
            old?.player = nil
            request?.cancel()
            request = nil
            let previous = stage
            stage = nil
            current = nil
            previous?.detach()
            let turn = rotation
            rotation = nil
            // Unlock the application before the dismissal starts, then request
            // the actual device orientation once the underlying UI is visible.
            turn?.unlock()
            let restore: () -> Void = { [weak self] in
                guard self?.rotation == nil else { return }
                turn?.restore()
            }
            let presented: UIViewController? = (old as UIViewController?) ?? previous
            if let presented, presented.presentingViewController != nil {
                if presented.isBeingDismissed, let transition = presented.transitionCoordinator {
                    transition.animate(alongsideTransition:nil) { _ in restore() }
                } else if !presented.isBeingDismissed {
                    presented.dismiss(animated:false,completion:restore)
                } else { restore() }
            } else { restore() }
        }
    }
}

/// A scoped landscape preference. Capture the interface before presenting the
/// player; after closing it, follow the physical phone if its pose is known.
/// UIKit device and interface landscape directions are opposite.
@MainActor
private final class PlaybackRotation {
    private weak var scene: UIWindowScene?
    private weak var root: UIViewController?
    private let initial: UIInterfaceOrientationMask
    private let previousMask: UIInterfaceOrientationMask
    private var enforced = false
    private var target: UIInterfaceOrientationMask?

    init?(root:UIViewController) {
        guard Preferences.shared.landscape, root.traitCollection.userInterfaceIdiom == .phone,
              let scene = root.view.window?.windowScene else { return nil }
        self.root = root
        self.scene = scene
        previousMask = AppOrientation.mask
        switch scene.interfaceOrientation {
        case .landscapeLeft: initial = .landscapeLeft
        case .landscapeRight: initial = .landscapeRight
        default: initial = .portrait
        }
    }

    func enter(_ controller:UIViewController) {
        guard !enforced, let scene = controller.view.window?.windowScene, scene === self.scene else { return }
        enforced = true
        UIDevice.current.beginGeneratingDeviceOrientationNotifications()
        AppOrientation.mask = .landscape
        controller.setNeedsUpdateOfSupportedInterfaceOrientations()
        scene.requestGeometryUpdate(.iOS(interfaceOrientations:.landscape)) { _ in }
    }

    func unlock() {
        guard enforced else { return }
        enforced = false
        // Return to how the app was before the player. Following the
        // physical pose meant a phone still held sideways stayed in
        // landscape after closing and never rotated back normally.
        target = initial
        UIDevice.current.endGeneratingDeviceOrientationNotifications()
        // Portrait must be allowed again even if a previous lock leaked
        // into the captured mask.
        AppOrientation.mask = previousMask.union(.portrait)
        root?.setNeedsUpdateOfSupportedInterfaceOrientations()
        // Ask immediately, before dismissal starts, not only after it:
        // a single post-dismissal request is often dropped while the
        // window settles, especially with AirPlay/external playback.
        if let scene, let target {
            scene.requestGeometryUpdate(.iOS(interfaceOrientations:target)) { _ in }
        }
    }

    func restore() {
        guard let scene, let target else { return }
        self.target = nil
        // Retry until the interface actually matches, not a fixed count:
        // dismissal, PiP and AirPlay route changes can each eat a request.
        let wanted: UIInterfaceOrientation = target == .portrait ? .portrait
            : target == .landscapeLeft ? .landscapeLeft : .landscapeRight
        func apply(_ attempt: Int) {
            guard attempt < 12 else { return }
            root?.setNeedsUpdateOfSupportedInterfaceOrientations()
            root?.presentedViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
            scene.requestGeometryUpdate(.iOS(interfaceOrientations:target)) { _ in }
            DispatchQueue.main.asyncAfter(deadline:.now() + 0.22) { [weak self] in
                guard let self, self.target == nil else { return }
                if scene.interfaceOrientation != wanted { apply(attempt + 1) }
            }
        }
        apply(0)
    }
}

/// AVKit and the app controls are *siblings*. AVKit can rearrange its own
/// subviews on rotation without moving the clock, poster or popover anchors.
@MainActor
final class MovieStage: UIViewController, UIPopoverPresentationControllerDelegate {
    private let movie: Playback
    fileprivate let video = AVPlayerViewController()
    private var controls: UIHostingController<ClassicTransport>?
    private var route: NSKeyValueObservation?
    private var detached = false

    init(movie: Playback) {
        self.movie = movie
        super.init(nibName:nil,bundle:nil)
        modalPresentationStyle = .fullScreen
        overrideUserInterfaceStyle = .dark
        isModalInPresentation = true
    }
    @available(*, unavailable)
    required init?(coder:NSCoder) { fatalError() }
    override var prefersStatusBarHidden: Bool { true }
    override var prefersHomeIndicatorAutoHidden: Bool { true }
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .allButUpsideDown }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        video.updatesNowPlayingInfoCenter = false
        video.allowsPictureInPicturePlayback = true
        video.canStartPictureInPictureAutomaticallyFromInline = true
        video.entersFullScreenWhenPlaybackBegins = false
        video.exitsFullScreenWhenPlaybackEnds = false
        video.showsPlaybackControls = false
        video.videoGravity = Preferences.shared.safeZone ? .resizeAspect : .resizeAspectFill
        video.player = movie.player
        pin(video)
        let transport = ClassicTransport(movie:movie, system:false,
            close:{ [weak self] in self?.movie.close() },
            fit:{ [weak self] fill in self?.video.videoGravity = fill ? .resizeAspectFill : .resizeAspect },
            tracks:{ [weak self] focus in self?.openMenu(focus) })
        let host = UIHostingController(rootView:transport)
        host.view.backgroundColor = .clear
        controls = host
        pin(host)
        if !movie.ticket.trailer {
            let tap = UITapGestureRecognizer(target:self,action:#selector(twoFinger))
            tap.numberOfTouchesRequired = 2
            tap.cancelsTouchesInView = false
            let hold = UILongPressGestureRecognizer(target:self,action:#selector(twoFingerAudio(_:)))
            hold.numberOfTouchesRequired = 2
            hold.minimumPressDuration = 0.45
            hold.cancelsTouchesInView = false
            tap.require(toFail:hold)
            view.addGestureRecognizer(tap)
            view.addGestureRecognizer(hold)
        }
        applyRoute()
        route = movie.player.observe(\.isExternalPlaybackActive,options:[.new]) { [weak self] _,_ in
            Task { @MainActor in self?.applyRoute() }
        }
    }
    private func pin(_ child:UIViewController) {
        addChild(child)
        let surface = child.view!
        surface.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(surface)
        NSLayoutConstraint.activate([
            surface.topAnchor.constraint(equalTo:view.topAnchor),
            surface.bottomAnchor.constraint(equalTo:view.bottomAnchor),
            surface.leadingAnchor.constraint(equalTo:view.leadingAnchor),
            surface.trailingAnchor.constraint(equalTo:view.trailingAnchor)
        ])
        child.didMove(toParent:self)
    }
    private func applyRoute() {
        guard !detached else { return }
        // A custom stage has exactly one set of controls for its entire life.
        video.showsPlaybackControls = false
        video.view.accessibilityElementsHidden = true
        video.view.isUserInteractionEnabled = false
        controls?.view.isUserInteractionEnabled = true
    }

    func detach() {
        guard !detached else { return }
        detached = true
        route?.invalidate()
        route = nil
        video.delegate = nil
        video.player = nil
    }
    @objc private func twoFinger() { openMenu(.subtitles) }
    @objc private func twoFingerAudio(_ press:UILongPressGestureRecognizer) {
        if press.state == .began { openMenu(.audio) }
    }
    private func openMenu(_ focus:CaptionFocus) {
        guard !detached, !movie.closed, presentedViewController == nil else { return }
        let sheet = UIHostingController(rootView:CaptionMenu(movie:movie,focus:focus))
        sheet.modalPresentationStyle = .popover
        sheet.view.backgroundColor = .clear
        sheet.overrideUserInterfaceStyle = .dark
        let rows = focus == .audio ? max(1,movie.voiceLabels.count) : 2 + movie.native.count + movie.available.count
        let bounds = view.safeAreaLayoutGuide.layoutFrame
        sheet.preferredContentSize = CGSize(width:min(300,max(200,bounds.width-32)),
            height:min(CGFloat(76 + 46 * rows), min(326,max(132,bounds.height - 98))))
        if let pop = sheet.popoverPresentationController {
            pop.delegate = self
            pop.sourceView = view
            pop.sourceRect = CGRect(x:bounds.maxX - (focus == .audio ? 119 : 32),
                                    y:bounds.maxY-44,width:2,height:2)
            pop.permittedArrowDirections = [.down,.right]
        }
        present(sheet,animated:true)
    }
    nonisolated func adaptivePresentationStyle(for controller:UIPresentationController) -> UIModalPresentationStyle { .none }
    nonisolated func adaptivePresentationStyle(for controller:UIPresentationController, traitCollection:UITraitCollection) -> UIModalPresentationStyle { .none }
}

// Content overlay only; it is deliberately not another player or a permanent X button.
struct NativeCaptions: View {
    let movie:Playback
    var body: some View {
        VStack {
            Spacer(minLength:0)
            if !movie.external && !movie.caption.isEmpty {
                Text(movie.caption).font(.headline).multilineTextAlignment(.center)
                    .lineLimit(4).minimumScaleFactor(0.75)
                    .padding(.horizontal,9).padding(.vertical,4)
                    .foregroundStyle(.white).background(.black.opacity(0.75),in:.rect(cornerRadius:7))
            }
        }.frame(maxWidth:.infinity,maxHeight:.infinity)
            .padding(.horizontal,20).padding(.bottom,65).allowsHitTesting(false)
    }
}
