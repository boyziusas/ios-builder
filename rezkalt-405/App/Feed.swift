import SwiftUI

struct Results: View {
  @Environment(Preferences.self) private var prefs
  @State private var nearBottom = false
  let feed: Feed
  var kind = Kind.all
  var genre: Link?
  var shelf: Bool?
  var rows = false
  var quietEmpty = false

  var body: some View {
    let _ = prefs.language
    let visible = feed.visible(kind, genre: genre, shelf: shelf)
    let shown = visible
    if shown.isEmpty && feed.issue == nil && (feed.page == 0 || feed.loading) {
      PlaceholderGrid()
    } else if rows {
      ForEach(shown) { work in SearchResult(work:work).padding(.vertical,4) }
    } else {
      GridShelf(items: shown, prefetch: {
        guard feed.page > 0 else { return }
        Task { await feed.next(kind: kind, genre: genre, shelf: shelf) }
      }).environment(\.posterRefresh,feed.posterRevision)
    }
    if let problem = feed.issue {
      if feed.cards.isEmpty {
        Retry(issue: problem) { Task { await feed.retry() } }
      } else {
        Button {
          Task { await feed.retry() }
        } label: {
          Label(t("Atnaujinti", "Refresh"), systemImage: "arrow.clockwise")
        }.buttonStyle(.glass).frame(maxWidth: .infinity, minHeight: 48)
      }
    } else if feed.shelf.more || feed.loading {
      Group {
        ProgressView()
      }
      .frame(maxWidth: .infinity, minHeight: 56)
      .onAppear { nearBottom = true }
      .onDisappear { nearBottom = false }
      .task(id: "\(feed.page)|\(visible.count)|\(feed.shelf.more)|\(feed.loading)|\(nearBottom)|\(kind.rawValue)|\(genre?.id ?? "")") {
        if !feed.loading && feed.shelf.more && feed.issue == nil && (nearBottom || visible.count < 9) {
          Task { await feed.next(kind: kind, genre: genre, shelf: shelf) }
        }
      }
    } else if !quietEmpty && visible.isEmpty && !feed.loading && feed.page > 0 && (shelf == nil || feed.cards.isEmpty) {
      ContentUnavailableView(t("Nieko nerasta", "No results"), systemImage: "magnifyingglass")
    }
  }
}

struct SearchScreen: View {
  @Environment(Preferences.self) private var prefs
  @State private var term = ""
  @State private var people = [Link]()
  @FocusState private var focused:Bool
  var active = true
  @State private var feed = Feed()
  private var query: String { term.trimmingCharacters(in: .whitespacesAndNewlines) }

  var body: some View {
    let _ = prefs.language
    ScrollView(.vertical, showsIndicators: true) {
      LazyVStack {
        if query.isEmpty {
          ContentUnavailableView(
            t("Įrašykite pavadinimą", "Enter a title"), systemImage: "magnifyingglass")
        } else {
          if !people.isEmpty {
            VStack(alignment:.leading,spacing:8) {
              Text(t("Kūrėjai ir aktoriai","Creators and actors")).font(AppType.section)
              VStack(spacing:0) {
                ForEach(people) { person in
                  NavigationLink(value:person) {
                    HStack(spacing:12) {
                      PersonAvatar(size:38,person:person)
                      VStack(alignment:.leading,spacing:2) {
                        Text(person.name).font(AppType.action).lineLimit(1)
                        Text(t("Visi filmai ir serialai","All movies and series"))
                          .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                      }
                      Spacer(minLength:0)
                      Image(systemName:"chevron.right").font(AppType.title).foregroundStyle(.secondary)
                    }.padding(.horizontal,12).frame(minHeight:58).contentShape(Rectangle())
                  }.buttonStyle(PressStyle())
                  if person.id != people.last?.id { Divider().padding(.leading,62) }
                }
              }.glassEffect(.regular,in:.rect(cornerRadius:22))
            }.padding(.bottom,10)
          }
          Results(feed: feed,rows:true,quietEmpty:!people.isEmpty)
        }
      }.padding(.horizontal)
    }
    .navigationTitle(t("Paieška", "Search")).navigationBarTitleDisplayMode(.inline)
    .searchable(
      text: $term, placement: .navigationBarDrawer(displayMode: .always),
      prompt: t("Pavadinimas arba pavardė · LT, EN, RU", "Title or surname · LT, EN, RU")
    )
    .searchFocused($focused)
    .task(id:active) {
      await Task.yield()
      if !Task.isCancelled { focused = active }
    }
    .scrollDismissesKeyboard(.immediately)
    .onChange(of: term) { _, _ in
      feed.prepare(term: query)
      people = []
    }
    .onSubmit(of: .search) { Task { await feed.open(term: query, force: true) } }
    .task(id: query) {
      guard !query.isEmpty else { people = []; return }
      do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
      async let preview = PeopleCache.shared.list(query)
      async let batch = People.suggest(query)
      async let opened: Void = feed.open(term: query)
      let initial = await preview
      if !Task.isCancelled { people = initial }
      let found = await batch
      if !Task.isCancelled { people = found }
      await opened
    }
  }
}

struct PersonScreen: View {
  @Environment(Preferences.self) private var prefs
  let link: Link
  @State private var filter = Kind.all
  @State private var feed = Feed()
  var body: some View {
    let _ = prefs.language
    ScrollView(.vertical, showsIndicators: true) {
      LazyVStack(spacing:16) {
        Picker(t("Tipas","Type"),selection:$filter) {
          Text(t("Visi","All")).tag(Kind.all)
          Text(t("Filmai","Movies")).tag(Kind.films)
          Text(t("Serialai","Series")).tag(Kind.shows)
        }.pickerStyle(.segmented)
        Results(feed: feed,kind:filter)
      }.padding(.horizontal)
    }
    .navigationTitle(link.name)
    .navigationBarTitleDisplayMode(.inline)
    .task {
      await PeopleCache.shared.note(link)
      if feed.page == 0 { await feed.open(path: link.path) }
    }
    .refreshable { await feed.open(path: link.path, force: true) }
  }
}

struct SearchResult: View {
  @Environment(Preferences.self) private var prefs
  let work: Work
  var body: some View {
    let _ = prefs.language
    NavigationLink(value: TitleRoute(work: work)) {
      HStack(spacing: 14) {
        Artwork(work: work).frame(width: 54, height: 78).clipShape(.rect(cornerRadius: 8))
          .accessibilityHidden(
            true)
        VStack(alignment: .leading, spacing: 6) {
          let lines = work.displayLines
          Text(lines.first ?? work.showName).font(AppType.action).lineLimit(2)
          ForEach(Array(lines.dropFirst()),id:\.self) { name in
            Text(name).font(.caption).foregroundStyle(.secondary).lineLimit(2)
          }
          Text(work.localizedSubline).font(.caption)
        }
        Spacer()
        Image(systemName: "chevron.right").font(AppType.title)
      }.multilineTextAlignment(.leading).contentShape(Rectangle())
    }.buttonStyle(.plain).contextMenu { WorkMenu(work: work) }
  }
}

struct PlaceholderGrid: View {
  @Environment(\.accessibilityReduceMotion) private var reduce
  @State private var shining = false
  var body: some View {
    LazyVGrid(columns: [GridItem(.adaptive(minimum: 112, maximum: 200), spacing: 10)], spacing: 16)
    {
      ForEach(0..<9, id: \.self) { _ in
        VStack(alignment: .leading, spacing: 8) {
          RoundedRectangle(cornerRadius: 11).aspectRatio(0.66, contentMode: .fit)
            .overlay {
              LinearGradient(colors: [.clear, .white.opacity(shining ? 0.28 : 0.05), .clear],
                             startPoint: .topLeading, endPoint: .bottomTrailing)
            }.clipShape(.rect(cornerRadius: 11))
          Capsule().frame(height: 12).padding(.trailing, 22)
          Capsule().frame(height: 9).padding(.trailing, 48)
        }
      }
    }.foregroundStyle(.primary.opacity(0.22))
      .onAppear {
        if !reduce { withAnimation(.easeInOut(duration: 1.15).repeatForever(autoreverses: true)) { shining = true } }
      }
      .accessibilityHidden(true)
  }
}
