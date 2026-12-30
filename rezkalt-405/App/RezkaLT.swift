import SwiftUI
import AVKit

@main
struct RezkaLT: App {
    @UIApplicationDelegateAdaptor(Background.self) private var background
    @State private var theater = Theater()
    @State private var library = Library()
    @State private var settings = Preferences.shared
    var body: some Scene {
        WindowGroup {
            MainTabs()
                .environment(theater).environment(library)
                .environment(Transfers.shared).environment(settings)
                .environment(\.locale, Locale(identifier: settings.language))
                .preferredColorScheme(settings.scheme).tint(.primary)
        }
    }
}

enum ProfilePage: Hashable { case profile, about, history, series, appearance, player, behavior }
enum SectionID: Hashable { case home, bookmarks, files, search, settings }

struct MainTabs: View {
    @Environment(Preferences.self) private var prefs
    @Environment(Theater.self) private var theater
    @Environment(Library.self) private var library
    @Environment(Transfers.self) private var transfers
    @Environment(\.scenePhase) private var phase
    @State private var selected = SectionID.home
    @State private var intake = ImportCenter()
    @State private var settingsPath = NavigationPath()

    var body: some View {
        let _ = prefs.language
        TabView(selection: $selected) {
            Tab(t("Pradžia","Home"), systemImage:"house.fill", value: SectionID.home) {
                Stack { Home() }
            }
            Tab(t("Žymės","Bookmarks"), systemImage:"square.grid.2x2.fill", value: SectionID.bookmarks) {
                Stack { Bookmarks() }
            }
            Tab(t("Failai","Files"), systemImage:"folder", value: SectionID.files) {
                Stack { FilesScreen(intake: intake, active: selected == .files) }
            }.badge(transfers.active)
            Tab(t("Paieška","Search"), systemImage:"magnifyingglass", value: SectionID.search) {
                Stack { SearchScreen(active:selected == .search) }
            }
            Tab(t("Nustatymai","Settings"), systemImage:"gearshape.fill", value: SectionID.settings) {
                Stack(path: $settingsPath) { SettingsScreen() }
            }
        }
        .tabBarMinimizeBehavior(.never)
        .background { BrowseDisplay(active:phase == .active && theater.active == nil).allowsHitTesting(false) }
        .background { CinemaHost(theater: theater, playback: theater.active).frame(width: 0,height: 0) }
        .onOpenURL(perform: openDocument)
        .onChange(of: intake.autoplay?.id) { _,_ in dispatchOpen() }
        .onChange(of: intake.picking) { _,_ in dispatchOpen() }
        .onChange(of: theater.active?.id) { _,_ in dispatchOpen() }
        .onChange(of: phase) { _, value in
            if value != .inactive { transfers.transition(background: value == .background) }
            theater.active?.backgroundTransition(background: value == .background)
            if value == .active { dispatchOpen() }
        }
        .task { await ImportCovers.shared.restore(transfers.files) }
        .task { await SeriesNotifier.check(library: library) }
    }

    private func dispatchOpen() {
        guard phase == .active, !intake.picking, let file = intake.autoplay else { return }
        intake.play(file, theater: theater, library: library)
    }

    private func openDocument(_ url: URL) {
        guard url.isFileURL else { return }
        if let current = theater.active { theater.close(current) }
        theater.cancelPending()
        intake.submit([url], transfers: transfers)
        selected = .files
    }
}

struct Stack<Content: View>: View {
    @State private var local = NavigationPath()
    @State private var catalogRoot = Feed()
    private let path: Binding<NavigationPath>?
    private let content: () -> Content

    init(path: Binding<NavigationPath>? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.path = path
        self.content = content
    }

    var body: some View {
        NavigationStack(path: path ?? $local) {
            content()
                .navigationDestination(for: HomeRoute.self) { route in
                    switch route {
                    case .catalog: Home(catalog: true, root: catalogRoot)
                    case .collections: CollectionsScreen(feed: catalogRoot)
                    }
                }
                .navigationDestination(for: TitleRoute.self) { title in
                    Details(work: title.work).id(title.work.id)
                }
                .navigationDestination(for: Work.self) { work in Details(work: work).id(work.id) }
                .navigationDestination(for: Record.self) { ExtendedInfo(record: $0) }
                .navigationDestination(for: CategoryRoute.self) { CatalogGrid(kind: $0.kind, genre: $0.genre) }
                .navigationDestination(for: CastRoute.self) { route in
                    FullCast(initial:route.initial,directory:route.directory)
                }
                .navigationDestination(for: Link.self) { link in PersonScreen(link: link) }
        }
    }
}

struct Retry: View {
    @Environment(Preferences.self) private var prefs
    let issue: Problem
    let retry: () -> Void
    var body: some View {
        let _ = prefs.language
        VStack(spacing: 6) {
            Text(issue.reason).font(.subheadline).multilineTextAlignment(.center)
            Button(action: retry) { Label(t("Bandyti dar kartą", "Try again"), systemImage: "arrow.clockwise") }
                .buttonStyle(.glass)
        }.padding(.vertical, 8).frame(maxWidth: .infinity)
    }
}
