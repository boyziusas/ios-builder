import SwiftUI
import AVKit
import MediaPlayer

/// Single compact control surface for the video player, including AirPlay.
/// Do not replace the normal controls with a second poster/receiver interface.
struct ClassicTransport: View {
    let movie: Playback
    let system: Bool
    let close: () -> Void
    let fit: (Bool) -> Void
    let tracks: (CaptionFocus) -> Void

    @State private var visible = true
    @State private var held: Float?
    @State private var sequence = 0
    @State private var interaction = false
    @State private var volume = false
    @State private var fill = !Preferences.shared.safeZone
    @State private var cue: String?
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilityReduceMotion) private var reduced
    private var external: Bool { movie.external }
    private var shown: Bool { visible || voiceOver || !movie.playing || interaction || volume }

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let compact = size.height < 330
            ZStack {
                if external || !system {
                    gesturePlane(width:size.width)
                    if shown {
                        layout(size:size, compact:compact)
                            .transition(.opacity)
                    }
                    if let cue, !external {
                        Text(cue).font(.headline.monospacedDigit()).padding(10)
                            .background(.black.opacity(0.65),in:.capsule)
                            .offset(y:compact ? -46 : -60).allowsHitTesting(false)
                    }
                }
                if !movie.caption.isEmpty && !external {
                    VStack {
                        Spacer()
                        Text(movie.caption).font(.headline).multilineTextAlignment(.center)
                            .lineLimit(4).minimumScaleFactor(0.75)
                            .padding(.horizontal,9).padding(.vertical,4)
                            .background(.black.opacity(0.75),in:.rect(cornerRadius:7))
                    }
                    .padding(.horizontal,16)
                    .padding(.bottom,system ? 62 : shown ? 99 : 16)
                    .allowsHitTesting(false)
                }
                if let issue = movie.switchIssue {
                    Text(issue).font(.footnote.weight(.medium)).multilineTextAlignment(.center)
                        .padding(12).background(.black.opacity(0.9),in:.rect(cornerRadius:14))
                        .frame(maxWidth:320).allowsHitTesting(false)
                }
            }
            .frame(width:size.width,height:size.height)
            .foregroundStyle(.white).tint(.white).preferredColorScheme(.dark)
        }
        .onChange(of:external) { _,_ in
            restoreRate()
            volume = false
            if !external { fit(fill) }
            reveal()
        }
        .onChange(of:movie.playing) { _,_ in reveal() }
        .onChange(of:movie.serial) { _,_ in restoreRate(); interaction = false; reveal() }
        .onDisappear(perform:restoreRate)
        .task(id:sequence) {
            do { try await Task.sleep(for:.milliseconds(3550)) } catch { return }
            if movie.playing && !volume && !interaction && held == nil && !voiceOver {
                withAnimation(reduced ? nil : .easeInOut(duration:0.19)) { visible = false }
            }
        }
        .task(id:cue) {
            guard cue != nil else { return }
            do { try await Task.sleep(for:.milliseconds(680)) } catch { return }
            cue = nil
        }
    }

    private func reveal() { visible = true; sequence &+= 1 }
    private func restoreRate() {
        if let rate = held, !movie.closed { movie.setSpeed(rate) }
        held = nil
    }
    private func gesturePlane(width:CGFloat) -> some View {
        Color.clear.contentShape(Rectangle())
            .onTapGesture(count:2) { point in
                guard !external else { return }
                if point.x < width * 0.35 { jump(-10) }
                else if point.x > width * 0.65 { jump(10) }
                else { movie.toggle(); reveal() }
            }
            .onTapGesture {
                if shown && movie.playing && !voiceOver {
                    withAnimation(reduced ? nil : .easeOut(duration:0.18)) { visible = false }
                } else { reveal() }
            }
            .onLongPressGesture(minimumDuration:0.45,maximumDistance:28) {
                guard !external, movie.playing, held == nil else { return }
                held = movie.speed
                movie.setSpeed(2)
                cue = "2×"
            } onPressingChanged: { pressed in
                if !pressed && held != nil { restoreRate(); reveal() }
            }
            .accessibilityHidden(true)
    }

    private func layout(size:CGSize, compact:Bool) -> some View {
        let inset = size.width < 380 ? CGFloat(10) : CGFloat(16)
        return VStack(spacing: compact ? 2 : 5) {
            topRow
            Spacer(minLength:0)
            // AirPlay placeholder draws a large TV icon dead-centre;
            // centre controls overlapped it. Drop them below the icon.
            playKeys(compact:compact)
                .offset(y: external ? (compact ? 44 : 84) : 0)
            Spacer(minLength:0)
            if size.height >= 330 {
                HStack(spacing:6) {
                    if let cover = movie.coverImage {
                        Image(uiImage:cover).resizable().interpolation(.high).scaledToFill()
                            .frame(width:26,height:39).clipShape(.rect(cornerRadius:4)).accessibilityHidden(true)
                    }
                    Text(movie.playbackTitle).font(.headline).lineLimit(1).shadow(radius:3)
                    Spacer(minLength:0)
                }.allowsHitTesting(false)
            }
            MovieSlider(movie:movie,dragging:$interaction,changed:reveal)
                .id(movie.serial).frame(height:44)
                .glassEffect(.regular.tint(.black.opacity(0.32)),in:.capsule)
            tools
        }
        .padding(.horizontal,inset).padding(.vertical,compact ? 3 : 7)
        .frame(maxWidth:980,maxHeight:.infinity)
        .background {
            if !external {
                LinearGradient(colors:[.black.opacity(0.48),.clear,.clear,.black.opacity(0.67)],
                               startPoint:.top,endPoint:.bottom).ignoresSafeArea().allowsHitTesting(false)
            }
        }
    }

    private var topRow: some View {
        HStack(spacing:8) {
            key("xmark",t("Uždaryti","Close"),action:close)
            RoutePickerView().frame(width:44,height:44)
                .glassEffect(.regular.tint(.black.opacity(0.32)),in:.circle)
                .accessibilityLabel("AirPlay")
            Spacer(minLength:2)
            if movie.loading || movie.waitingForData || movie.switching {
                ProgressView().tint(.white).controlSize(.small).accessibilityLabel(t("Kraunama","Loading"))
            }
            key(movie.muted ? "speaker.slash.fill" : "speaker.wave.2.fill",t("Garsumas","Volume")) {
                volume.toggle()
            }
            .popover(isPresented:$volume) {
                VolumePanel(movie:movie).frame(width:224,height:70)
                    .presentationCompactAdaptation(.popover)
            }
            .onChange(of:volume) { _,_ in reveal() }
        }.frame(height:44)
    }

    private func key(_ symbol:String,_ label:String, edge:CGFloat = 44, action:@escaping () -> Void) -> some View {
        Button { action(); reveal() } label: {
            Image(systemName:symbol).font(.system(size:edge >= 54 ? 24 : 18,weight:.semibold))
                .frame(width:edge,height:edge).contentShape(Circle())
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.tint(.black.opacity(0.32)).interactive(),in:.circle)
        .accessibilityLabel(label)
    }

    private func jump(_ seconds:Double) {
        movie.skip(seconds)
        cue = seconds < 0 ? "−10 s" : "+10 s"
        reveal()
    }
    private func playKeys(compact:Bool) -> some View {
        let pause = movie.playing || movie.waitingForData
        return HStack(spacing: compact ? 24 : 34) {
            key("gobackward.10",t("Atgal 10 sekundžių","Back 10 seconds"),edge:compact ? 44 : 48) { jump(-10) }
            key(pause ? "pause.fill" : "play.fill",pause ? t("Pristabdyti","Pause") : t("Leisti","Play"),
                edge:compact ? 54 : 62) { movie.toggle() }
            key("goforward.10",t("Pirmyn 10 sekundžių","Forward 10 seconds"),edge:compact ? 44 : 48) { jump(10) }
        }
    }

    private var tools: some View {
        HStack(spacing:0) {
            if !movie.ticket.direct && !movie.ticket.trailer && !movie.ticket.key.work.path.hasPrefix("local/") && movie.source?.url.isFileURL != true {
                serverMenu
            }
            Spacer(minLength:0)
            HStack(spacing:0) {
                speedMenu
                if !movie.ticket.trailer {
                    Button { reveal(); tracks(.audio) } label: { icon("waveform") }
                        .accessibilityLabel(t("Garsas","Audio"))
                }
                if !external {
                    Button {
                        fill.toggle()
                        fit(fill)
                        reveal()
                    } label: { icon(fill ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right") }
                    .accessibilityLabel(fill ? t("Sutalpinti","Fit") : t("Išplėsti","Fill"))
                }
                if !movie.ticket.trailer {
                    Button { reveal(); tracks(.subtitles) } label: {
                        icon(movie.captionsOff ? "captions.bubble" : "captions.bubble.fill")
                    }.accessibilityLabel(t("Subtitrai","Subtitles"))
                }
            }.glassEffect(.regular.tint(.black.opacity(0.34)),in:.capsule)
        }.buttonStyle(.plain).frame(height:44)
    }

    private func icon(_ name:String) -> some View {
        Image(systemName:name).font(.system(size:17,weight:.medium))
            .frame(width:44,height:44).contentShape(Rectangle())
    }
    private var speedMenu: some View {
        Menu {
            ForEach([Float(0.5),0.75,1,1.25,1.5,1.75,2],id:\.self) { rate in
                Button { movie.setSpeed(rate); reveal() } label: {
                    let label = rate.formatted() + "×"
                    if movie.speed == rate { Label(label,systemImage:"checkmark") }
                    else { Text(label) }
                }
            }
        } label: { icon("speedometer") }
        .accessibilityLabel(t("Greitis","Speed"))
    }
    private var serverMenu: some View {
        Menu {
            Section(t("Serveris","Server")) {
                ForEach(ViewingServer.allCases,id:\.self) { choice in
                    Button { movie.switchServer(choice); reveal() } label: {
                        if choice == movie.playingServer { Label(choice.label,systemImage:"checkmark") }
                        else { Text(choice.label) }
                    }
                }
            }
            if !movie.variants.isEmpty {
                Section(t("Kokybė","Quality")) {
                    Button("Auto") { movie.chooseQuality(nil); reveal() }
                    ForEach(movie.variants) { variant in
                        Button { movie.chooseQuality(variant); reveal() } label: {
                            if variant.height == movie.chosenQuality && variant.bandwidth == movie.chosenBitRate {
                                Label(variant.label,systemImage:"checkmark")
                            } else { Text(variant.label) }
                        }
                    }
                }
            }
        } label: {
            HStack(spacing:5) {
                Image(systemName:"square.stack.3d.up")
                Text(movie.playingServer?.label ?? "Auto").font(.caption.weight(.medium)).lineLimit(1)
            }.padding(.horizontal,12).frame(minWidth:44,maxWidth:118,minHeight:44)
                .contentShape(Capsule())
        }.glassEffect(.regular.tint(.black.opacity(0.32)),in:.capsule)
        .accessibilityLabel(t("Serveris ir kokybė","Server and quality"))
    }
}

private struct VolumePanel: View {
    let movie:Playback
    var body: some View {
        HStack(spacing:8) {
            Button {
                if Preferences.shared.volume < 0.001 {
                    Preferences.shared.volume = 1
                    movie.setMuted(false)
                } else { movie.setMuted(!movie.muted) }
            } label: {
                Image(systemName:movie.muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .frame(width:40,height:44)
            }.accessibilityLabel(movie.muted ? t("Įjungti garsą","Unmute") : t("Nutildyti","Mute"))
            SystemVolume().frame(height:28)
        }.padding(.horizontal,16).preferredColorScheme(.dark)
    }
}

private struct SystemVolume: UIViewRepresentable {
    func makeUIView(context:Context) -> MPVolumeView {
        let volume = MPVolumeView()
        volume.showsRouteButton = false
        volume.tintColor = .white
        return volume
    }
    func updateUIView(_ uiView:MPVolumeView,context:Context) {}
}

/// Both time labels reserve their own columns. The drag lives in the middle
/// column's local coordinates, and commits one seek when the finger lifts.
private struct MovieSlider: View {
    let movie: Playback
    @Binding var dragging: Bool
    let changed: () -> Void
    @GestureState private var draft: Double?
    private var clock: TransportTime {
        TransportTime(time:draft ?? movie.position,duration:movie.duration)
    }
    var body: some View {
        let time = clock
        return HStack(spacing:10) {
            Text(TransportTime.label(time.elapsed)).fixedSize()
            if let remaining = time.remaining, let fraction = time.fraction {
                track(time,fraction:fraction)
                Text("−" + TransportTime.label(remaining)).fixedSize()
            } else {
                Spacer(minLength:0)
                if movie.loading || movie.waitingForData { ProgressView().controlSize(.mini) }
            }
        }
        .font(.system(size:12,weight:.medium).monospacedDigit())
        .padding(.horizontal,15)
        .onChange(of:draft != nil) { _, flag in dragging = flag; changed() }
        .onDisappear { dragging = false }
    }

    private func track(_ time:TransportTime, fraction:Double) -> some View {
        GeometryReader { area in
            let width = max(0,area.size.width)
            let height:CGFloat = draft == nil ? 5 : 8
            Capsule().fill(.white.opacity(0.29))
                .overlay(alignment:.leading) {
                    Rectangle().fill(.white).frame(width:width * CGFloat(fraction))
                }
                .frame(width:width,height:height).clipShape(Capsule())
                .frame(width:width,height:44).contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance:0,coordinateSpace:.local)
                    .updating($draft) { event, state, _ in
                        state = time.target(x:Double(event.location.x),width:Double(width))
                    }
                    .onEnded { event in
                        guard let at = time.target(x:Double(event.location.x),width:Double(width)) else { return }
                        movie.seek(to:at,toleranceSeconds:0.2)
                        changed()
                    })
        }
        .frame(height:44)
        .accessibilityElement(children:.ignore)
        .accessibilityLabel(t("Žiūrėjimo vieta","Playback position"))
        .accessibilityValue(TransportTime.label(time.elapsed))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: movie.skip(10)
            case .decrement: movie.skip(-10)
            @unknown default: break
            }
            changed()
        }
    }
}
