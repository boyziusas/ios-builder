import SwiftUI

struct ProfessionalToggleStyle: ToggleStyle {
    @Environment(\.colorScheme) private var scheme
    func makeBody(configuration: Configuration) -> some View {
        HStack {
            configuration.label
            Spacer(minLength: 12)
            Button {
                withAnimation(.snappy(duration: 0.2)) { configuration.isOn.toggle() }
            } label: {
                Capsule()
                    .fill(
                        configuration.isOn ? Color.primary
                            : (scheme == .dark ? Color.black : Color.white))
                    .overlay(
                        Capsule().strokeBorder(
                            scheme == .dark ? Color.white : Color.black, lineWidth: 1))
                    .frame(width: 58, height: 28)
                    .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                        Circle().fill(
                            configuration.isOn ? Color(uiColor: .systemBackground)
                                : (scheme == .dark ? Color.white : Color.black))
                            .overlay(Circle().strokeBorder(Color.primary, lineWidth: 0.5))
                            .shadow(color: .black.opacity(0.28), radius: 2, y: 1)
                            .frame(width: 24, height: 24).padding(2)
                    }
            }.buttonStyle(.plain)
                .accessibilityValue(configuration.isOn ? "On" : "Off")
                .accessibilityAddTraits(configuration.isOn ? .isSelected : [])
                .sensoryFeedback(.selection, trigger: configuration.isOn)
        }
    }
}

struct AppearanceSettings: View {
    @Environment(Preferences.self) private var preferences
    @Environment(Library.self) private var library
    @Environment(\.colorScheme) private var scheme
    private var card: Color { scheme == .dark ? .black : .white }
    private var page: Color { Color(.systemBackground) }

    var body: some View {
        @Bindable var prefs = preferences
        ScrollView(.vertical, showsIndicators: true) {
            VStack(spacing: 22) {
                Picker(t("Tema", "Theme"), selection: $prefs.mode) {
                    Text(t("Sistema", "System")).tag("system")
                    Text(t("Tamsi", "Dark")).tag("dark")
                    Text(t("Balta", "White")).tag("light")
                }.pickerStyle(.segmented).tint(.primary).controlSize(.large)
                VStack(spacing: 14) {
                    Toggle(t("Rodyti balsų skaičių", "Show votes count"), isOn: $prefs.showVotes)
                        .font(.body)
                    Divider()
                    ratingsPreview
                }.padding(.horizontal, 18).padding(.vertical, 16)
                    .background(card, in: .rect(cornerRadius: 28))
                    .overlay(
                        RoundedRectangle(cornerRadius: 28)
                            .strokeBorder(Color.primary.opacity(0.18), lineWidth: 0.5))
                VStack(alignment: .leading, spacing: 10) {
                    Toggle(t("Rodyti originalius pavadinimus", "Show original titles"),
                           isOn: $prefs.originalTitles).font(.body)
                        .padding(.horizontal, 18).padding(.vertical, 14)
                        .background(card, in: .capsule)
                        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.18), lineWidth: 0.5))
                    Text(t(
                        "Rodyti filmų ir serialų pavadinimus originalo kalba vietoj lietuviškų, kai jie yra.",
                        "Display movie and series titles in their original language instead of Lithuanian, when available."))
                        .font(.subheadline).foregroundStyle(.secondary)
                        .padding(.horizontal, 18)
                }
                Picker(t("Kalba", "Language"), selection: $prefs.language) {
                    Text("Lietuvių").tag("lt")
                    Text("English").tag("en")
                }.padding(.horizontal, 18).padding(.vertical, 8)
                    .background(card, in: .capsule)
                    .overlay(Capsule().strokeBorder(Color.primary.opacity(0.18), lineWidth: 0.5))
            }.padding(.horizontal, 16).padding(.top, 18).padding(.bottom, 96)
                .frame(maxWidth: 690)
        }.background(page)
            .toggleStyle(ProfessionalToggleStyle())
            .navigationTitle(t("Išvaizda", "Appearance")).navigationBarTitleDisplayMode(.inline)
    }

    private var ratingsPreview: some View {
        let item = library.data.saved.first(where: { $0.ratingFraction != nil && $0.votes != nil })
        return VStack(spacing: 8) {
            if let item {
                Text(item.tileName(original: preferences.originalTitles))
                    .font(.subheadline.weight(.semibold)).lineLimit(1)
                rating(
                    name: "IMDb", value: item.score ?? "—",
                    votes: preferences.showVotes ? item.votes : nil,
                    fraction: item.ratingFraction ?? 0)
            } else {
                Text(t("Pavyzdys", "Example")).font(.subheadline.weight(.semibold))
                rating(name: "IMDb", value: "—", votes: nil, fraction: 0)
            }
            Text(
                t("Balsai", "Votes") + ": "
                    + (preferences.showVotes ? t("rodoma", "shown") : t("paslėpta", "hidden"))
            ).font(.caption).foregroundStyle(.primary)
        }
    }

    private func rating(name: String, value: String, votes: Int?, fraction: Double) -> some View {
        VStack(spacing: 5) {
            Text(name).font(.subheadline)
            HStack(spacing: 4) {
                Text(value).font(.title2.weight(.medium)).monospacedDigit()
                if let votes {
                    Text("(" + votes.formatted(.number.notation(.compactName)) + ")")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            }.lineLimit(1).minimumScaleFactor(0.7)
            stars.opacity(0.22).overlay(alignment: .leading) {
                stars.mask(alignment: .leading) {
                    GeometryReader { geo in
                        Rectangle().frame(width: geo.size.width * CGFloat(fraction))
                    }
                }
            }.accessibilityHidden(true)
        }.frame(maxWidth: .infinity)
    }

    private var stars: some View {
        HStack(spacing: 2) {
            ForEach(0..<5, id: \.self) { _ in Image(systemName: "star.fill") }
        }.font(.system(size: 13))
    }
}

struct PlayerSettings: View {
    @AppStorage("localAppleControls4") private var nativeControls = true
    @Environment(Preferences.self) private var preferences
    var body: some View {
        @Bindable var prefs = preferences
        Form {
            Section {
                Toggle(t("Sisteminiai grotuvo valdikliai","System player controls"),isOn:$nativeControls)
            } footer: {
                Text(t("„Apple“ valdikliai ir dialogų paryškinimas, jei palaikoma. Bakstelėkite dviem pirštais, kad importuotumėte subtitrus. Palaikykite du pirštus, kad pasirinktumėte įgarsinimą. „AirPlay“ naudoja įprastą grotuvą.",
                       "Apple controls and Enhance Dialogue where supported. Tap with two fingers for subtitles, or hold two fingers for audio. AirPlay uses the normal player."))
            }
            Section {
                Toggle(t("Naudoti saugią zoną", "Use safe area"), isOn: $prefs.safeZone)
                SafeZoneDemo(enabled: preferences.safeZone)
            } header: {
                Label(t("Saugi zona", "Safe area"), systemImage: "iphone")
            } footer: {
                Text(
                    t(
                        "Aplink ekrano išpjovą ir „Dynamic Island“ paliekama laisva vieta.",
                        "Keep video clear of the notch and Dynamic Island."))
            }
            Section {
                Toggle(t("Pasukti horizontaliai", "Force landscape"), isOn: $prefs.landscape)
            } header: {
                Label(t("Orientacija", "Orientation"), systemImage: "rotate.left")
            } footer: {
                Text(
                    t(
                        "Išjungus šį nustatymą grotuvas seka telefono padėtį.",
                        "Turn off to follow the device orientation."))
            }
            Section {
                Toggle(t("Leisti kitą seriją", "Autoplay next episode"), isOn: $prefs.nextEpisode)
            } footer: {
                Text(
                    t(
                        "Pasibaigus serijai automatiškai leisti kitą to paties sezono seriją.",
                        "Continue with the next episode in the same season."))
            }
            Section {
                Picker(t("Pageidaujama kokybė","Preferred quality"),selection:$prefs.quality) {
                    ForEach(QualityPolicy.limits,id:\.self) { code in
                        Text(code == QualityPolicy.ask ? t("Klausti kaskart","Ask every time") : QualityPolicy.name(code)).tag(code)
                    }
                }.pickerStyle(.menu)
            } footer: {
                Text(t("„Auto“ prisitaiko prie ryšio. Jei pasirinktos raiškos nėra, naudojama aukščiausia to serverio raiška.",
                       "Auto adjusts to your connection. If your choice is missing, the highest quality on this server is used."))
            }
            Section {
                Picker(selection: $prefs.subtitles) {
                    Text(t("Išjungti", "Off")).tag(SubtitleMode.off)
                    Text(t("Automatiškai", "Automatic")).tag(SubtitleMode.auto)
                    #if !REZKALT_SDK26
                    if #available(iOS 27, *) {
                        Text(t("Transkripcija","Transcribed")).tag(SubtitleMode.transcribed)
                    }
                    #endif
                    Text("Lietuvių").tag(SubtitleMode.lt)
                    Text("English").tag(SubtitleMode.en)
                } label: {
                    Label(t("Subtitrai", "Subtitles"), systemImage: "captions.bubble")
                }
                AudioOptions()
                Text(t("Grotuve bakstelėkite dviem pirštais, kad pasirinktumėte subtitrus arba importuotumėte SRT ar VTT failą.",
                       "Tap the player with two fingers to choose subtitles or import an SRT or VTT file.")).font(.footnote).foregroundStyle(.secondary)
            }
        }.modifier(OptionsStyle(title: t("Grotuvas", "Player")))
    }
}

struct SafeZoneDemo: View {
    @Environment(Preferences.self) private var prefs
    let enabled: Bool
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.colorScheme) private var theme
    var body: some View {
        let _ = prefs.language
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let ink = theme == .dark ? Color.white : Color.black
            ZStack {
                RoundedRectangle(cornerRadius: h * 0.2, style: .continuous).fill(ink)
                Rectangle().fill(Color(.systemBackground))
                    .clipShape(.rect(cornerRadius: enabled ? 0 : h * 0.16))
                    .padding(.horizontal, enabled ? w * 0.128 : w * 0.026)
                    .padding(.vertical, h * 0.052)
                HStack {
                    Capsule().fill(ink).frame(width: w * 0.055, height: h * 0.32)
                    Spacer()
                    Capsule().fill(ink).frame(width: max(2, w * 0.009), height: h * 0.32)
                }.padding(.horizontal, w * 0.048)
            }.animation(reduced ? nil : .snappy(duration: 0.24), value: enabled)
        }.aspectRatio(1.95, contentMode: .fit).frame(maxWidth: 300).padding(.vertical, 8)
            .frame(maxWidth: .infinity).accessibilityHidden(true)
    }
}

struct BehaviorSettings: View {
    @Environment(Preferences.self) private var preferences
    @State private var cacheBytes: Int64 = 0
    @State private var clearingCache = false
    @State private var confirmClear = false
    @State private var clearedNotice = false
    var body: some View {
        @Bindable var prefs = preferences
        Form {
            Section {
                Picker(t("Saugoti atsisiuntimus", "Save downloads to"), selection: $prefs.documents) {
                    Text(t("Programoje", "App")).tag(false)
                    Text(t("Failuose", "Files")).tag(true)
                }
                Toggle(t("Siųsti fone", "Download files in the background"), isOn: $prefs.background)
            } header: {
                Label(t("Atsisiuntimai", "Downloads"), systemImage: "square.and.arrow.down")
            } footer: {
                Text(
                    t(
                        "Vieta taikoma naujiems vaizdo failams. HLS paketus saugo „iOS“.",
                        "The destination applies to new video files. iOS manages HLS packages."))
            }
            Section {
                Picker(t("Bendrinimo tipas", "Share menu type"), selection: $prefs.shareTitle) {
                    Text(t("Nuoroda", "Website")).tag(false)
                    Text(t("Su pavadinimu", "Include title")).tag(true)
                }
            } header: {
                Label(t("Bendrinimas", "Share menu"), systemImage: "square.and.arrow.up")
            }
            Section {
                Picker(t("Pradinė kategorija", "Startup page"), selection: $prefs.startup) {
                    Text(t("Naujausi", "Latest")).tag(0)
                    Text(t("Populiariausi", "Popular")).tag(3)
                    Text(t("Filmai", "Movies")).tag(1)
                    Text(t("Serialai", "Series")).tag(2)
                }
            } header: {
                Label(t("Pradinė kategorija", "Startup page"), systemImage: "square.grid.2x2")
            }
            Section {
                HStack {
                    Label(t("Podėlio dydis", "Cache size"), systemImage: "internaldrive")
                    Spacer()
                    Text(ByteCountFormatter.string(fromByteCount: cacheBytes, countStyle: .file))
                        .foregroundStyle(.secondary).monospacedDigit()
                }
                Button(role: .destructive) {
                    confirmClear = true
                } label: {
                    HStack {
                        Label(
                            clearedNotice ? t("Podėlis išvalytas", "Cache cleared")
                                : t("Išvalyti podėlį", "Clear cache"),
                            systemImage: clearedNotice ? "checkmark.circle.fill" : "trash")
                        if clearingCache {
                            Spacer()
                            ProgressView().controlSize(.small)
                        }
                    }
                }.disabled(clearingCache)
            } header: {
                Label(t("Podėlis", "Cache"), systemImage: "externaldrive")
            } footer: {
                Text(t(
                    "Išvalo viršelių, katalogo ir suderinamumo failų podėlį. Atsisiuntimai ir importuoti failai nebus paliesti.",
                    "Clears artwork, catalog and compatibility caches. Downloads and imported files will not be touched."))
            }
            Section {
                ShareLink(item: Diagnostics.exportFile()) {
                    Label(t("Eksportuoti logus", "Export logs"), systemImage: "doc.text")
                }
            } header: {
                Label(t("Diagnostika", "Diagnostics"), systemImage: "stethoscope")
            } footer: {
                Text(t("Importo, grojimo ir klaidų įrašai viename .txt faile.",
                       "Import, playback and error records in one .txt file."))
            }
            Section {
                Toggle(t("Saugoti žiūrėjimo istoriją", "Save watch history"), isOn: $prefs.history)
            } header: {
                Label(t("Istorija", "Watch history"), systemImage: "clock")
            } footer: {
                Text(
                    t(
                        "Išjungus nauji įrašai nebus pridedami prie „Tęsti žiūrėjimą“.",
                        "Turn off to stop adding new items to Continue watching."))
            }
        }
        .modifier(OptionsStyle(title: t("Veikimas", "Behavior")))
        .task { cacheBytes = await AppCache.sizeInBytes() }
        .confirmationDialog(
            t("Išvalyti podėlį?", "Clear cache?"),
            isPresented: $confirmClear,
            titleVisibility: .visible
        ) {
            Button(t("Išvalyti", "Clear"), role: .destructive) {
                clearingCache = true
                Task {
                    await AppCache.clear()
                    cacheBytes = await AppCache.sizeInBytes()
                    clearingCache = false
                    clearedNotice = true
                    try? await Task.sleep(for: .seconds(2.5))
                    clearedNotice = false
                }
            }
            Button(t("Atšaukti", "Cancel"), role: .cancel) {}
        } message: {
            Text(t(
                "Atsisiuntimai ir importuoti failai nebus paliesti.",
                "Downloads and imported files will not be touched."))
        }
    }
}

struct CompactForm: ViewModifier {
    func body(content: Content) -> some View {
        content.listSectionSpacing(20)
            .listRowInsets(EdgeInsets(top: 5, leading: 14, bottom: 5, trailing: 14))
            .environment(\.defaultMinListRowHeight, 38)
            .font(.subheadline)
            .foregroundStyle(.primary).tint(.primary)
            .toggleStyle(ProfessionalToggleStyle())
    }
}

struct OptionsStyle: ViewModifier {
    let title: String
    func body(content: Content) -> some View {
        content.modifier(CompactForm()).navigationTitle(title).navigationBarTitleDisplayMode(.inline)
    }
}
enum Identity {
    static var build: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let number = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        return "\(version) (\(number))"
    }
}

struct AudioOptions: View {
    @Environment(Preferences.self) private var preferences
    var body: some View {
        @Bindable var prefs = preferences
        let _ = preferences.language
        HStack(spacing: 12) {
            Image(systemName: preferences.volume == 0 ? "speaker.slash" : "speaker.wave.2")
                .frame(width: 28)
            Slider(value: $prefs.volume, in: 0...1).controlSize(.regular).accessibilityLabel(t("Garsumas", "Volume"))
            Text(preferences.volume.formatted(.percent.precision(.fractionLength(0))))
                .font(.subheadline.monospacedDigit()).frame(minWidth: 48)
        }
        Toggle(isOn: $prefs.preservePitch) {
            Label(t("Išlaikyti balso aukštį", "Preserve pitch"), systemImage: "waveform")
        }.toggleStyle(ProfessionalToggleStyle())
    }
}

struct SmallPanel<Content: View>: View {
    let title: String
    let height: CGFloat
    @ViewBuilder let content: () -> Content
    @Environment(Preferences.self) private var prefs
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var type
    var body: some View {
        let _ = prefs.language
        VStack(spacing: 14) {
            Text(title).font(.headline).multilineTextAlignment(.center).padding(.horizontal, 48)
                .frame(maxWidth: .infinity, minHeight: 48)
                .overlay(alignment: .trailing) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark").frame(width: 32, height: 32)
                    }
                    .buttonStyle(.glass).accessibilityLabel(t("Uždaryti", "Close"))
                }
            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 16) { content() }
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.bottom)
            }
        }
        .padding(.horizontal, 20).padding(.top, 14)
        .presentationDetents(type.isAccessibilitySize ? [.medium, .large] : [.height(height)])
          .presentationDragIndicator(.visible)
          .presentationBackground(.ultraThinMaterial)
          .presentationCornerRadius(30)
        .presentationCompactAdaptation(.popover)
    }
}

enum Diagnostics {
    static func exportFile() -> URL {
        let out = URL.temporaryDirectory.appendingPathComponent("RezkaLT-logai.txt")
        var text = "Rezka LT " + Identity.build + "\n"
        text += ISO8601DateFormatter().string(from: Date()) + "\n\n"
        let log = URL.applicationSupportDirectory.appendingPathComponent("import-events.txt")
        text += (try? String(contentsOf: log, encoding: .utf8)) ?? "(logų dar nėra)\n"
        try? text.write(to: out, atomically: true, encoding: .utf8)
        return out
    }
}

// Cache size + clearing. Only regenerable caches: poster images, catalog
// JSON and compatibility scratch. Downloads and imported files live
// elsewhere and are never touched here.
enum AppCache {
    static var directories: [URL] {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return [
            Images.diskDirectory,
            base.appendingPathComponent("catalog120", isDirectory: true),
            URL.cachesDirectory.appendingPathComponent("Compatible", isDirectory: true),
            URL.cachesDirectory.appendingPathComponent("BrowsePictures408", isDirectory: true),
        ]
    }

    static func sizeInBytes() async -> Int64 {
        let folders = directories
        let sharedDisk = Int64(URLCache.shared.currentDiskUsage)
        return await Task.detached(priority: .utility) {
            let fm = FileManager.default
            var total = sharedDisk
            var seen = Set<String>()
            for folder in folders where seen.insert(folder.standardizedFileURL.path).inserted {
                guard let enumerator = fm.enumerator(
                    at: folder,
                    includingPropertiesForKeys: [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileSizeKey],
                    options: [.skipsHiddenFiles]
                ) else { continue }
                while let item = enumerator.nextObject() as? URL {
                    guard let values = try? item.resourceValues(forKeys: [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileSizeKey]),
                          values.isRegularFile == true else { continue }
                    total += Int64(values.totalFileAllocatedSize ?? values.fileSize ?? 0)
                }
            }
            return total
        }.value
    }

    @MainActor static func clear() async {
        await Images.shared.clearCache()
        await Catalog.shared.clearCache()
        await CataloguePool.shared.clearCache()
        Feed.clearSearchCache()
        URLCache.shared.removeAllCachedResponses()
        let compatible = URL.cachesDirectory.appendingPathComponent("Compatible", isDirectory: true)
        await Task.detached(priority: .utility) {
            try? FileManager.default.removeItem(at: compatible)
        }.value
    }
}

