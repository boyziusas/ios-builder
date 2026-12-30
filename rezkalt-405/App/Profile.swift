import SwiftUI
import UserNotifications

struct Profile: View {
  @Environment(Preferences.self) private var prefs
  @Environment(Library.self) private var library
  @Environment(\.colorScheme) private var scheme
  private var surface: Color { scheme == .dark ? .black : .white }

  var body: some View {
    let _ = prefs.language
    ScrollView(.vertical, showsIndicators: true) {
      VStack(spacing: 12) {
        NavigationLink(value: ProfilePage.about) {
          version
        }
        NavigationLink(value: ProfilePage.history) {
          ProfileCard(
            name: t("Tęsti žiūrėjimą", "Continue watching"), symbol: "clock",
            summary: t(
              "Tęskite filmus ir serialus nuo tos vietos, kur sustojote.",
              "Continue watching movies and series where you left off."), count: library.data.history.count)
        }
        NavigationLink(value: ProfilePage.series) {
          ProfileCard(
            name: t("Serialų naujienos", "Series updates"), symbol: "timer",
            summary: t(
              "Patikrinkite, ar jau yra naujų jūsų serialų serijų.",
              "Check for new episodes of the series you follow."), count: library.data.saved.filter(\.series).count)
        }
      }.buttonStyle(PressStyle())
        .frame(maxWidth: 690).padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 96)
    }
    .background(Color(.systemBackground))
    .navigationTitle(t("Profilis", "Profile"))
    .navigationBarTitleDisplayMode(.inline)
  }

  private var version: some View {
    HStack(spacing: 12) {
      Image(systemName: "star.fill").font(.system(size: 15, weight: .semibold)).frame(width: 36, height: 36)
        .background(Color(.systemBackground), in: .circle).overlay(Circle().strokeBorder(Color.primary.opacity(0.22), lineWidth: 0.5))
      VStack(alignment: .leading, spacing: 2) {
        Text("Rezka LT").font(.body.weight(.semibold))
        Text(t("Apie", "About")).font(.subheadline).foregroundStyle(.secondary)
      }
      Spacer(minLength: 4)
      Text(Identity.build).font(AppType.action).monospacedDigit()
        .multilineTextAlignment(.trailing).minimumScaleFactor(0.83)
    }.padding(.horizontal, 16).padding(.vertical, 12).frame(minHeight: 62).background(surface, in: .rect(cornerRadius: 16))
      .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.primary.opacity(0.18), lineWidth: 0.5))
      .contentShape(Rectangle())
  }
}

struct ProfileCard: View {
  @Environment(Preferences.self) private var prefs
  let name: String
  let symbol: String
  let summary: String
  var count: Int? = nil
  @Environment(\.colorScheme) private var scheme
  var body: some View {
    let _ = prefs.language
    HStack(spacing: 10) {
      VStack(alignment: .leading, spacing: 4) {
        Label(name, systemImage: symbol).font(.body.weight(.semibold))
        Text(summary).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.leading).fixedSize(
          horizontal: false, vertical: true)
      }
      Spacer(minLength: 4)
      if let count {
        Text(count, format: .number).font(AppType.action).monospacedDigit()
          .foregroundStyle(.secondary)
      }
      Image(systemName: "chevron.right").font(AppType.title)
        .foregroundStyle(.secondary)
    }.padding(.horizontal, 16).padding(.vertical, 13).frame(maxWidth: .infinity, minHeight: 68, alignment: .leading)
      .background(scheme == .dark ? Color.black : Color.white, in: .rect(cornerRadius: 16))
      .overlay(
        RoundedRectangle(cornerRadius: 16)
          .strokeBorder(Color.primary.opacity(0.18), lineWidth: 0.5))
      .contentShape(Rectangle())
  }
}

struct SettingsScreen: View {
  @Environment(Preferences.self) private var prefs
  var body: some View {
    let _ = prefs.language
    Form {
      Section {
        NavigationLink(value: ProfilePage.appearance) {
          Label(t("Išvaizda", "Appearance"), systemImage: "paintbrush.pointed")
        }
        NavigationLink(value: ProfilePage.player) {
          Label(t("Grotuvas", "Player"), systemImage: "rectangle.inset.filled.and.person.filled")
        }
        NavigationLink(value: ProfilePage.behavior) {
          Label(t("Veikimas", "Behavior"), systemImage: "slider.horizontal.3")
        }
        NavigationLink(value: ProfilePage.profile) {
          Label(t("Profilis", "Profile"), systemImage: "person.crop.circle")
        }
      }
    }.modifier(CompactForm())
      .navigationDestination(for: ProfilePage.self) { page in
        switch page {
        case .profile: Profile()
        case .about: AboutScreen()
        case .history: History()
        case .series: SeriesOverview()
        case .appearance: AppearanceSettings()
        case .player: PlayerSettings()
        case .behavior: BehaviorSettings()
        }
      }
      .navigationTitle(t("Nustatymai", "Settings")).navigationBarTitleDisplayMode(.inline)
  }
}

struct AboutScreen: View {
  @Environment(Preferences.self) private var prefs
  var body: some View {
    let _ = prefs.language
    Form {
      Section {
        LabeledContent(t("Programa", "Application"), value: "Rezka LT")
        LabeledContent(t("Versija", "Build"), value: Identity.build)
        LabeledContent(t("Katalogas", "Catalog"), value: ViewingServer.allCases.filter { $0 != .auto }.map(\.label).joined(separator: ", "))
      }.font(.subheadline).foregroundStyle(.primary, .primary)
    }.modifier(CompactForm()).navigationTitle(t("Apie", "About")).navigationBarTitleDisplayMode(.inline)
  }
}

struct SeriesOverview: View {
  @Environment(Preferences.self) private var prefs
  @Environment(Library.self) private var library
  @State private var found = [String: Int]()
  @State private var error: Problem?
  @State private var attempt = 0
  @State private var loading = false
  private var shows: [Work] {
    var best = [String: Work]()
    for work in library.data.saved where work.series {
      let key = work.cardID
      if let current = best[key], (current.seasonNumber ?? 0) >= (work.seasonNumber ?? 0) {
        continue
      }
      best[key] = work
    }
    return best.values.sorted { $0.showName < $1.showName }
  }
  private func watched(_ work: Work) -> Int {
    library.data.history.filter { $0.key.work.cardID == work.cardID }.map(\.key.episode).max() ?? 0
  }
  var body: some View {
    let _ = prefs.language
    List {
      ForEach(shows) { work in
        NavigationLink(value: work) {
          HStack(spacing: 12) {
            Artwork(work: work).frame(width: 46, height: 66).clipShape(.rect(cornerRadius: 7))
            VStack(alignment: .leading, spacing: 4) {
              Text(work.tileName(original: prefs.originalTitles)).font(AppType.action).lineLimit(2)
              if let year = work.displayYear {
                Text(year).font(AppType.detail).monospacedDigit().foregroundStyle(.secondary)
              }
              if let number = found[work.id] {
                if watched(work) > 0 && number > watched(work) {
                  Label(
                    t("Nauja serija", "New episode") + " · E\(number)",
                    systemImage: "sparkles"
                  ).font(.caption.weight(.bold))
                } else {
                  Text(t("Naujausia serija", "Latest episode") + " · E\(number)")
                    .font(.caption)
                }
              } else if loading {
                Text(t("Tikrinama…", "Checking…")).font(.caption)
              }
            }
          }
        }
        .swipeActions {
          Button { library.data.clearSaved([work.cardID]) } label: {
            Label(t("Nebesekti", "Unfollow"), systemImage: "bell.slash")
          }.tint(.primary)
        }
        .contextMenu {
          Button { library.data.clearSaved([work.cardID]) } label: {
            Label(t("Nebesekti serialo", "Unfollow series"), systemImage: "bell.slash")
          }.tint(.primary)
        }
      }
      if loading { ProgressView().frame(maxWidth: .infinity) }
      if let error { Retry(issue: error) { attempt += 1 } }
    }.listStyle(.plain)
      .contentMargins(.bottom, 84, for: .scrollContent)
      .overlay {
        if shows.isEmpty {
          ContentUnavailableView(
            t("Išsaugokite serialą žymėse", "Bookmark a series first"), systemImage: "timer",
            description: Text(t(
              "Sekite naujų jūsų serialų serijų pasirodymą.",
              "Track the release of new episodes of the series you watch.")))
        }
      }
      .navigationTitle(t("Serialų naujienos", "Series updates")).navigationBarTitleDisplayMode(
        .inline
      )
      .task(id: attempt) {
        await SeriesNotifier.requestIfNeeded()
        await check()
      }
      .refreshable { attempt += 1 }
  }
  private func check() async {
    loading = true
    defer { loading = false }
    error = nil
    let targets = shows
    let force = attempt > 0
    var failures = 0
    await withTaskGroup(of: (String, Int?).self) { group in
      for work in targets {
        group.addTask {
          let info = try? await Catalog.shared.details(work, force: force)
          return (work.id, info?.episodes.map(\.number).max())
        }
      }
      for await (id, number) in group {
        if Task.isCancelled { return }
        if let number {
          found[id] = number
          if let work = targets.first(where: { $0.id == id }) {
            await SeriesNotifier.observe(work: work, episode: number, watched: watched(work))
          }
        } else { failures += 1 }
      }
    }
    if failures > 0 && found.isEmpty && !targets.isEmpty { error = .offline }
  }
}
struct History: View {
  static func clock(_ seconds: Double) -> String {
    let total = max(0, Int(seconds.rounded()))
    return String(format: "%d:%02d:%02d", total / 3600, total / 60 % 60, total % 60)
  }
  @Environment(Library.self) private var library
  @Environment(Transfers.self) private var transfers
  @Environment(Theater.self) private var theater
  @Environment(Preferences.self) private var prefs
  @State private var editing = false
  @State private var marked = Set<String>()
  var body: some View {
    let _ = prefs.language
    List {
      if editing && !library.data.history.isEmpty {
        HStack(spacing: 10) {
          Button(t("Pažymėti visus", "Mark all")) { marked = Set(library.data.history.map(\.id)) }
          Button(t("Išvalyti žymėjimą", "Clear marks")) { marked.removeAll() }
          Spacer()
          Button(t("Išvalyti", "Clear")) {
            guard !marked.isEmpty else { return }
            library.data.clearHistory(marked)
            marked.removeAll(); editing = false
          }.foregroundStyle(.primary).disabled(marked.isEmpty)
        }.font(AppType.action)
      }
      ForEach(library.data.history) { item in
        HStack(spacing: 10) {
          if editing {
            Button {
              if marked.contains(item.id) { marked.remove(item.id) } else { marked.insert(item.id) }
            } label: {
              Image(systemName: marked.contains(item.id) ? "checkmark.circle.fill" : "circle").font(.title3)
            }.buttonStyle(.plain)
          }
          HistoryRow(item: item)
        }
      }
    }.listStyle(.plain)
      .toolbar {
        if !library.data.history.isEmpty {
          ToolbarItem(placement: .topBarTrailing) {
            Button(editing ? t("Baigti", "Done") : t("Žymėti", "Mark")) {
              editing.toggle(); if !editing { marked.removeAll() }
            }
          }
        }
      }
      .background(Color(.systemBackground))
      .contentMargins(.bottom, 84, for: .scrollContent)
      .overlay {
        if library.data.history.isEmpty {
          ContentUnavailableView(
            t("Istorija tuščia", "No watch history"), systemImage: "clock",
            description: Text(t(
              "Tęskite filmus ir serialus nuo tos vietos, kur sustojote.",
              "Continue watching movies and series where you left off.")))
        }
      }
      .overlay(alignment: .bottom) {
        if let item = library.data.history.first(where: { theater.preparing($0.key) }) {
          HStack(spacing: 10) {
            ProgressView()
            Text(t("Kraunama", "Loading") + " · " + prefs.server.label)
              .font(AppType.action)
          }.padding(.horizontal, 18).padding(.vertical, 12)
            .glassEffect(.regular, in: .capsule)
            .padding(.bottom, 96)
            .accessibilityLabel(t("Kraunama", "Loading") + " " + item.key.title)
        }
      }
      .task { await prefetchTop() }
      .onDisappear { theater.cancelPending() }
      .navigationTitle(t("Tęsti žiūrėjimą", "Continue watching"))
      .navigationBarTitleDisplayMode(.inline)
  }
  private func prefetchTop() async {
    guard !ProcessInfo.processInfo.isLowPowerModeEnabled else { return }
    for item in library.data.history.prefix(1) {
      if transfers.files.first(where: { $0.id == item.id })?.url != nil { continue }
      var record = Catalog.shared.peek(item.key.work)
      if record == nil { record = try? await Catalog.shared.details(item.key.work) }
      if let episode = record?.episodes.first(where: { $0.number == item.key.episode }) {
        await Sources.shared.prefetch(episode, work: item.key.work, server: Preferences.shared.server)
      }
      if Task.isCancelled { return }
    }
  }
}

struct HistoryRow: View {
  let item: Resume
  @Environment(Library.self) private var library
  @Environment(Transfers.self) private var transfers
  @Environment(Theater.self) private var theater
  @Environment(Preferences.self) private var prefs
  private var local: Stream? {
    transfers.files.first { $0.id == item.id }?.url.map { Stream(url: $0) }
  }
  var body: some View {
    let _ = prefs.language
    Button {
      theater.open(Ticket(key: item.key, episode: nil, source: local, server: prefs.server), library: library)
    } label: {
      HStack(spacing: 12) {
        FilePoster(key: item.key)
        VStack(alignment: .leading, spacing: 5) {
          Text(
            item.key.episode > 0
              ? item.key.work.tileName(original: prefs.originalTitles) + " · E\(item.key.episode)"
              : item.key.work.tileName(original: prefs.originalTitles)
          ).font(AppType.action).lineLimit(2)
          Text(History.clock(item.time)
            + (item.length > item.time
              ? " · " + t("liko ", "left ") + History.clock(item.length - item.time) : ""))
            .font(.caption).monospacedDigit().foregroundStyle(.secondary)
          ProgressView(value: item.fraction)
          if let failure = theater.failure, failure.ticket.key.id == item.id {
            Text(failure.reason.reason).font(.footnote)
          }
        }
        if theater.preparing(item.key) {
          ProgressView()
        } else {
          Image(systemName: "play.circle.fill").font(.title3)
        }
      }.contentShape(Rectangle())
    }.buttonStyle(.plain)
      .contextMenu {
        if local == nil {
          ForEach(ViewingServer.allCases, id: \.self) { server in
            Button(server.label) {
              prefs.server = server
              theater.open(Ticket(key: item.key, episode: nil, source: nil, server: server), library: library)
            }
          }
        }
      }
      .swipeActions {
        Button(role: .destructive) {
          theater.cancel(item.key)
          library.data.forget(item.id)
        } label: {
          Label(t("Pašalinti", "Remove"), systemImage: "trash.fill").labelStyle(.iconOnly)
        }.tint(.red).accessibilityLabel(t("Pašalinti", "Remove"))
      }
  }
}

enum SeriesNotifier {
  @MainActor static func check(library: Library) async {
    var seen = Set<String>()
    let shows = library.data.saved.filter { $0.series && seen.insert($0.cardID).inserted }
    for work in shows {
      let info = try? await Catalog.shared.details(work)
      guard let number = info?.episodes.map(\.number).max() else { continue }
      let watched = library.data.history.filter { $0.key.work.cardID == work.cardID }.map(\.key.episode).max() ?? 0
      await observe(work: work, episode: number, watched: watched)
    }
  }
  @MainActor static func observe(work: Work, episode: Int, watched: Int) async {
    let knownKey = "series-known-" + work.cardID
    let known = UserDefaults.standard.integer(forKey: knownKey)
    guard known > 0 else {
      UserDefaults.standard.set(episode, forKey: knownKey)
      return
    }
    guard episode > known else { return }
    UserDefaults.standard.set(episode, forKey: knownKey)
    guard watched > 0 && episode > watched else { return }
    await notify(work: work, episode: episode)
  }
  @MainActor static func requestIfNeeded() async {
    let center = UNUserNotificationCenter.current()
    let settings = await center.notificationSettings()
    guard settings.authorizationStatus == .notDetermined else { return }
    _ = try? await center.requestAuthorization(options: [.alert, .badge, .sound])
  }
  @MainActor static func notify(work: Work, episode: Int) async {
    let key = "series-notified-" + work.cardID
    let seen = UserDefaults.standard.integer(forKey: key)
    guard episode > seen else { return }
    let center = UNUserNotificationCenter.current()
    let settings = await center.notificationSettings()
    guard settings.authorizationStatus == .authorized
      || settings.authorizationStatus == .provisional else { return }
    UserDefaults.standard.set(episode, forKey: key)
    let content = UNMutableNotificationContent()
    content.title = work.tileName(original: Preferences.shared.originalTitles)
    content.body = t("Nauja serija", "New episode") + " · E\(episode)"
    content.sound = .default
    let request = UNNotificationRequest(
      identifier: key + "-\(episode)", content: content,
      trigger: UNTimeIntervalNotificationTrigger(timeInterval: 1, repeats: false))
    try? await center.add(request)
  }
}
