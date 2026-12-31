import SwiftUI

/// Mini liquid-glass sheet: fixed compact height, blurry transparent
/// material behind the content instead of an opaque near-full-screen page.
struct MiniGlassSheet: ViewModifier {
  var height: CGFloat
  var work: Work? = nil
  var posterKey: String? = nil
  @Environment(\.dynamicTypeSize) private var type
  @Environment(\.colorScheme) private var scheme
  func body(content: Content) -> some View {
    content
      .presentationDetents(type.isAccessibilitySize ? [.medium, .large] : [.height(height)])
      .presentationDragIndicator(.visible)
      .presentationBackground {
        ZStack {
          Rectangle().fill(.ultraThinMaterial)
          if let work {
            Artwork(work: work, hero: true, posterKey: posterKey)
              .scaleEffect(1.12)
              .blur(radius: 26)
              .opacity(scheme == .dark ? 0.34 : 0.22)
              .mask(
                LinearGradient(
                  stops: [
                    .init(color: .white.opacity(0.95), location: 0.0),
                    .init(color: .white.opacity(0.55), location: 0.55),
                    .init(color: .white.opacity(0.18), location: 1.0),
                  ],
                  startPoint: .top, endPoint: .bottom
                )
              )
              .allowsHitTesting(false)
              .accessibilityHidden(true)
            LinearGradient(
              colors: [
                Color(uiColor: .systemBackground).opacity(scheme == .dark ? 0.28 : 0.42),
                Color(uiColor: .systemBackground).opacity(scheme == .dark ? 0.58 : 0.72),
              ],
              startPoint: .top, endPoint: .bottom
            )
            .allowsHitTesting(false)
          }
        }
      }
      .presentationCornerRadius(30)
      .presentationCompactAdaptation(.sheet)
  }
}

struct WatchServers: View {
  let current: ViewingServer
  var work: Work? = nil
  var posterKey: String? = nil
  let scan:WatchScan
  let choose: (ViewingServer) -> Void
  let direct: () -> Void
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    VStack(alignment:.leading,spacing:10) {
      HStack {
        Text(t("Pasirinkite šaltinį","Choose source")).font(AppType.section)
        Spacer()
        Button { dismiss() } label: {
          Image(systemName:"xmark").font(AppType.title).frame(width:36,height:36)
        }.buttonStyle(.glass).buttonBorderShape(.circle).accessibilityLabel(t("Uždaryti","Close"))
      }.padding(.horizontal,18).padding(.top,16)
      ScrollView(.vertical) {
        VStack(spacing:0) {
          Button(action:direct) {
            HStack(spacing:12) {
              Image(systemName:"link").frame(width:21)
              Text(t("Tiesioginis adresas","Direct media URL"))
              Spacer(minLength:0)
              Image(systemName:"chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            }.padding(.horizontal,16).frame(minHeight:52).contentShape(Rectangle())
          }.buttonStyle(.plain)
          Divider().padding(.horizontal,16)
          ForEach(ViewingServer.allCases,id:\.self) { server in
            Button { choose(server) } label: {
              HStack(spacing:12) {
                Image(systemName:"checkmark").font(.body.weight(.medium))
                  .opacity(current == server ? 1 : 0).frame(width:21)
                Text(server == .ziuri ? "Žiūri" : server.label).lineLimit(1)
                Spacer(minLength:0)
                indicator(server)
              }.padding(.horizontal,16).frame(minHeight:52).contentShape(Rectangle())
            }.buttonStyle(.plain)
              .accessibilityAddTraits(current == server ? .isSelected : [])
            if server != ViewingServer.allCases.last! { Divider().padding(.leading,49) }
          }
        }.padding(.vertical,4)
          .background { RoundedRectangle(cornerRadius:20,style:.continuous).fill(.regularMaterial).opacity(0.84) }
          .padding(.horizontal,18).padding(.bottom,10)
      }.scrollIndicators(.visible)
        .scrollBounceBehavior(.basedOnSize)
    }.modifier(MiniGlassSheet(height: 284, work: work, posterKey: posterKey))
      .presentationContentInteraction(.scrolls)
  }
}

private extension WatchServers {
  @ViewBuilder func indicator(_ server:ViewingServer) -> some View {
    if scan.active {
      if scan.available.contains(server) || (server == .auto && !scan.available.isEmpty) {
        Label(t("Paruošta","Ready"),systemImage:"checkmark.circle.fill")
          .font(.footnote.weight(.medium)).foregroundStyle(.green)
      } else if let problem = scan.issues[server], server != .auto {
        let reason = problem == .verification ? t("Patvirtinimas","Verification") :
          (problem == .missing ? t("Nerasta","No match") : t("Nepasiekiama","Unavailable"))
        Text(reason).font(.footnote).foregroundStyle(.secondary)
      } else if server == .auto && scan.issues.count >= ViewingServer.native.count {
        Text(t("Nerasta","No match")).font(.footnote).foregroundStyle(.secondary)
      } else {
        ProgressView().controlSize(.small)
      }
    }
  }
}

struct WatchQuality: View {
  let alternative:String?
  let facts: Facts
  let server: String
  let automatic:Bool
  let season:Int?
  let number:Int
  let ready: Bool
  let issue: Problem?
  @Binding var voice: Int?
  var work: Work? = nil
  var posterKey: String? = nil
  let back: () -> Void
  let retry: () -> Void
  let tryAll: () -> Void
  let choose: (QualityVariant?) -> Void
  @Environment(\.dynamicTypeSize) private var typeSize
  private var height: CGFloat {
    if issue != nil { return typeSize.isAccessibilitySize ? 510 : (typeSize > .xLarge ? 342 : 268) }
    if !ready && alternative != nil { return 275 }
    let count = ready ? 1 + facts.variants.count + (facts.voices.count > 1 ? 1 : 0) : 2
    return min(532, max(225, 146 + CGFloat(count) * 53))
  }

  var body: some View {
    VStack(spacing:12) {
      ZStack {
        VStack(spacing:2) {
          Text(issue != nil ? t("Srautas nepasiekiamas","Stream unavailable") :
                ready ? t("Pasirinkite kokybę","Select quality") : t("Ieškoma srauto","Finding a stream"))
            .font(AppType.section)
          Text(server + (season.map { "  ·  S\($0) E\(number)" } ?? ""))
            .font(.caption).foregroundStyle(.secondary)
        }.padding(.horizontal,44).multilineTextAlignment(.center)
        HStack {
          Button(action:back) {
            Image(systemName:"chevron.left").font(.body.weight(.semibold))
              .frame(width:36,height:36)
          }.buttonStyle(.glass).buttonBorderShape(.circle).accessibilityLabel(t("Atgal","Back"))
          Spacer()
        }
      }.padding(.top,18)
      if let issue {
        Text(automatic && (issue == .missing || issue == .stream)
             ? t("Nerasta tinkamo srauto. Galite bandyti dar kartą.", "No compatible stream found. You can try again.")
             : issue == .stream ? t("Šaltinis nepateikė tinkamo vaizdo srauto.", "No compatible video stream on this source.")
             : issue.reason)
          .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(.top,10)
        let layout = typeSize > .xLarge ? AnyLayout(VStackLayout(spacing:10)) : AnyLayout(HStackLayout(spacing:10))
        layout {
          Button(action:automatic ? back : tryAll) {
            Text(automatic ? t("Kiti šaltiniai","Sources") : alternative ?? t("Tikrinti kitus","Try others"))
              .font(.body.weight(.semibold)).multilineTextAlignment(.center)
              .padding(.horizontal,8).frame(maxWidth:.infinity,minHeight:52)
              .foregroundStyle(Color(uiColor:.systemBackground))
              .background(Color.primary,in:Capsule()).contentShape(Capsule())
          }.buttonStyle(PressStyle())
          Button(action:retry) {
            Text(t("Kartoti","Retry")).font(.body.weight(.medium))
              .padding(.horizontal,8).frame(maxWidth:.infinity,minHeight:52)
              .foregroundStyle(.primary)
              .background(Color(uiColor:.tertiarySystemFill),in:Capsule()).contentShape(Capsule())
          }.buttonStyle(PressStyle())
        }.frame(maxWidth:316).padding(.top,4)
      } else if ready {
        ScrollView {
          VStack(spacing:0) {
            if facts.voices.count > 1 {
              Picker(t("Įgarsinimas","Audio"),selection:$voice) {
                Text("Auto").tag(nil as Int?)
                ForEach(facts.voices.indices,id:\.self) { i in Text(facts.voices[i]).tag(Optional(i)) }
              }.pickerStyle(.menu).frame(maxWidth:.infinity, minHeight:52,alignment:.leading)
              Divider()
            }
            row("Auto",option:nil)
            ForEach(facts.variants) { item in
              Divider()
              row(item.label,option:item)
            }
          }.padding(.horizontal,19)
            .background(Color(.secondarySystemBackground), in:.rect(cornerRadius:23))
        }.scrollBounceBehavior(.basedOnSize)
      } else {
        ProgressView {
          Text(automatic
               ? t("Tikrinami šaltiniai (\(ViewingServer.native.count))","Checking sources (\(ViewingServer.native.count))")
               : t("Tikrinama, ar vaizdas atkuriamas","Verifying video playback"))
            .font(.subheadline).foregroundStyle(.secondary)
        }.frame(maxWidth:.infinity, minHeight:76)
        if !automatic, let alternative {
          Button(action:tryAll) {
            Label(alternative,systemImage:"checkmark.circle.fill")
              .font(.body.weight(.medium)).padding(.horizontal,18).frame(minHeight:48)
              .foregroundStyle(Color(uiColor:.systemBackground)).background(Color.primary,in:Capsule())
          }.buttonStyle(PressStyle())
        }
      }
      Spacer(minLength:0)
    }.padding(.horizontal,20)
      .modifier(MiniGlassSheet(height: height, work: work, posterKey: posterKey))
      .presentationContentInteraction(.scrolls)
  }

  private func row(_ title:String,option:QualityVariant?) -> some View {
    Button { choose(option) } label: {
      Text(title).font(.body.weight(.medium)).frame(maxWidth:.infinity,minHeight:52,alignment:.leading).contentShape(Rectangle())
    }.buttonStyle(.plain)
  }
}

struct DirectMediaSheet: View {
  let open: (Stream) -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var address = ""
  @State private var permission = false
  @FocusState private var focused: Bool
  var body: some View {
    VStack(alignment:.leading,spacing:16) {
      HStack {
        Text(t("Tiesioginis adresas","Direct media URL")).font(AppType.section)
        Spacer()
        Button(t("Uždaryti","Close")) { dismiss() }.buttonStyle(.glass)
      }
      TextField("https://…/video.m3u8",text:$address)
        .textContentType(.URL).keyboardType(.URL).textInputAutocapitalization(.never)
        .autocorrectionDisabled().focused($focused)
        .padding(12).background(Color(.secondarySystemBackground),in:.rect(cornerRadius:14))
      Text(t("HTTPS · MP4, MOV arba HLS (.m3u8)","HTTPS · MP4, MOV or HLS (.m3u8)"))
        .font(.footnote).foregroundStyle(.secondary)
      Toggle(t("Turiu teisę atkurti šį įrašą","I have permission to play this media"),isOn:$permission)
        .font(.subheadline)
      Button {
        guard permission, let url = DirectMedia.url(address) else { return }
        focused = false
        dismiss()
        open(Stream(url:url,server:"Direct media"))
      } label: {
        Label(t("Žiūrėti","Watch"),systemImage:"play.fill").font(.headline)
          .frame(maxWidth:.infinity,minHeight:52).foregroundStyle(Color(uiColor:.systemBackground))
          .background(Color.primary,in:Capsule()).contentShape(Capsule())
          .opacity(permission && DirectMedia.url(address) != nil ? 1 : 0.45)
      }.buttonStyle(PressStyle()).disabled(!permission || DirectMedia.url(address) == nil)
    }.padding(20)
      .modifier(MiniGlassSheet(height: 320))
      .task { focused = true }
  }
}


/// Download flow: tap Download -> choose server -> see quality and file
/// extension/container -> confirm. Nothing transfers before confirmation.
struct DownloadPicker: View {
  let work: Work
  let episode: Episode?
  let prepared: Stream?
  var posterKey: String? = nil
  let scan: WatchScan
  let confirm: (DownloadPlan, Stream?) -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var server: ViewingServer?
  @State private var stream: Stream?
  @State private var facts = Facts()
  @State private var loading = false
  @State private var issue: Problem?
  @State private var variant: QualityVariant?

  private func extensionLabel(_ stream: Stream, variant: QualityVariant?) -> String {
    if stream.hls { return "HLS (.movpkg)" }
    let ext = (variant?.url ?? stream.url).pathExtension.lowercased()
    return ext.isEmpty ? t("Failas", "File") : "." + ext
  }
  private var qualityLabel: String {
    if let variant { return variant.label }
    if let quality = facts.quality { return quality }
    if let stream, (240...4320).contains(stream.rank) { return "\(stream.rank)p" }
    return "Auto"
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text(server == nil ? t("Pasirinkite serverį", "Choose server")
             : t("Kokybė ir formatas", "Quality and format"))
          .font(AppType.section)
        Spacer()
        Button { dismiss() } label: {
          Image(systemName: "xmark").font(AppType.title).frame(width: 36, height: 36)
        }.buttonStyle(.glass).buttonBorderShape(.circle)
          .accessibilityLabel(t("Uždaryti", "Close"))
      }.padding(.horizontal, 18).padding(.top, 16)

      if let server {
        if loading {
          ProgressView(t("Tikrinama kokybė…", "Checking quality…"))
            .frame(maxWidth: .infinity, minHeight: 120)
        } else if let issue {
          VStack(spacing: 12) {
            Text(issue.reason).foregroundStyle(.secondary).multilineTextAlignment(.center)
            Button(t("Kiti serveriai", "Other servers")) {
              self.server = nil
              self.issue = nil
            }.buttonStyle(.glass)
          }.frame(maxWidth: .infinity, minHeight: 120).padding(.horizontal, 18)
        } else if let stream {
          ScrollView(.vertical) {
            VStack(spacing: 0) {
              row(title: "Auto", detail: extensionLabel(stream, variant: nil),
                  selected: variant == nil) { variant = nil }
              ForEach(facts.variants) { item in
                Divider().padding(.leading, 16)
                row(title: item.label,
                    detail: extensionLabel(stream, variant: item)
                      + (item.bandwidth > 0
                         ? " · " + String(format: "%.1f Mbps", Double(item.bandwidth) / 1_000_000)
                         : ""),
                    selected: variant == item) { variant = item }
              }
              if facts.variants.isEmpty {
                Divider().padding(.leading, 16)
                row(title: qualityLabel, detail: extensionLabel(stream, variant: nil),
                    selected: true) {}
              }
            }.padding(.vertical, 4)
              .background(.regularMaterial, in: .rect(cornerRadius: 20))
              .padding(.horizontal, 20)
          }.scrollBounceBehavior(.basedOnSize)
          Button {
            let plan = DownloadPlan(
              server: server, variant: variant,
              quality: qualityLabel,
              container: extensionLabel(stream, variant: variant))
            confirm(plan, stream)
          } label: {
            Text(t("Atsisiųsti", "Download") + " · "
                 + (server == .ziuri ? "Žiūri" : server.label)
                 + " · " + qualityLabel
                 + " · " + extensionLabel(stream, variant: variant))
              .font(.headline).lineLimit(1).minimumScaleFactor(0.8)
              .frame(maxWidth: .infinity, minHeight: 52)
              .foregroundStyle(Color(uiColor: .systemBackground))
              .background(Color.primary, in: Capsule()).contentShape(Capsule())
          }.buttonStyle(PressStyle()).padding(.horizontal, 20).padding(.bottom, 14)
        }
      } else {
        ScrollView(.vertical) {
          VStack(spacing: 0) {
            ForEach(ViewingServer.allCases, id: \.self) { choice in
              Button { pick(choice) } label: {
                HStack(spacing: 12) {
                  Image(systemName: "arrow.down.circle").frame(width: 21)
                  Text(choice == .ziuri ? "Žiūri" : choice.label).lineLimit(1)
                  Spacer(minLength: 0)
                  if scan.active {
                    if scan.available.contains(choice)
                        || (choice == .auto && !scan.available.isEmpty) {
                      Label(t("Paruošta", "Ready"), systemImage: "checkmark.circle.fill")
                        .font(.footnote.weight(.medium)).foregroundStyle(.green)
                    } else if scan.issues[choice] != nil {
                      Text(t("Nepasiekiama", "Unavailable"))
                        .font(.footnote).foregroundStyle(.secondary)
                    } else {
                      ProgressView().controlSize(.small)
                    }
                  }
                  Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                }.padding(.horizontal, 16).frame(minHeight: 52).contentShape(Rectangle())
              }.buttonStyle(.plain)
              if choice != ViewingServer.allCases.last { Divider().padding(.leading, 49) }
            }
          }.padding(.vertical, 4)
            .background(.regularMaterial, in: .rect(cornerRadius: 20))
            .padding(.horizontal, 20).padding(.bottom, 14)
        }.scrollBounceBehavior(.basedOnSize)
      }
    }
    .modifier(MiniGlassSheet(height: 284, work: work, posterKey: posterKey))
    .presentationContentInteraction(.scrolls)
  }

  private func row(title: String, detail: String, selected: Bool,
                   action: @escaping () -> Void) -> some View {
    Button(action: action) {
      HStack(spacing: 12) {
        Image(systemName: "checkmark").font(.body.weight(.medium))
          .opacity(selected ? 1 : 0).frame(width: 21)
        Text(title)
        Spacer(minLength: 0)
        Text(detail).foregroundStyle(.secondary)
      }.padding(.horizontal, 16).frame(minHeight: 52).contentShape(Rectangle())
    }.buttonStyle(.plain)
      .accessibilityAddTraits(selected ? .isSelected : [])
  }

  private func pick(_ choice: ViewingServer) {
    server = choice
    issue = nil
    variant = nil
    if let prepared, choice == .auto || prepared.serverLabel == choice.label {
      stream = prepared
      loading = true
      Task {
        let loaded = await Facts.read(prepared)
        facts = loaded
        loading = false
      }
      return
    }
    guard let episode else { issue = .unavailable; return }
    loading = true
    Task {
      do {
        let found = try await Sources.shared.get(episode, work: work, server: choice)
        stream = found
        facts = await Facts.read(found)
      } catch {
        issue = Problem.classify(error)
      }
      loading = false
    }
  }
}
