import SwiftUI

struct GenreMenu: View {
  @Environment(Preferences.self) private var prefs
  let feed: Feed
  @Binding var genre: Link?
  var body: some View {
    let _ = prefs.language
    if !feed.tags.isEmpty || genre != nil {
      Menu {
        Button {
          genre = nil
        } label: {
          if genre == nil {
            Label(t("Visi žanrai", "All genres"), systemImage: "checkmark")
          } else {
            Text(t("Visi žanrai", "All genres"))
          }
        }
        ForEach(Link.distinctGenres(feed.tags + Link.catalogGenres)) { item in
          Button {
            genre = item
          } label: {
            if genre?.id == item.id {
              Label(item.localizedGenre, systemImage: "checkmark")
            } else {
              Text(item.localizedGenre)
            }
          }
        }
      } label: {
        Label(genre?.localizedGenre ?? t("Visi žanrai", "All genres"), systemImage: "line.3.horizontal.decrease")
          .font(AppType.action).lineLimit(1).minimumScaleFactor(0.85)
      }.buttonStyle(.glass)
    }
  }
}

struct CatalogGrid: View {
  @Environment(Preferences.self) private var prefs
  @State private var feed = Feed()
  @State private var kind: Kind
  @State private var genre: Link?
  private var selection: String { "\(kind.rawValue)|\(genre?.id ?? "")" }
  init(kind: Kind = .all, genre: Link? = nil) {
    _kind = State(initialValue: kind)
    _genre = State(initialValue: genre)
  }

  var body: some View {
    let _ = prefs.language
    ScrollView(.vertical, showsIndicators: true) {
      LazyVStack(spacing: 16) {
        TypeBar(kind: $kind)
        Results(feed: feed, kind: kind, genre: genre).transaction { $0.animation = nil }
      }.padding(.horizontal, 16).padding(.top, 10)
    }
    .navigationTitle(genre?.localizedGenre ?? t("Katalogas", "Catalog"))
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      ToolbarItem(placement: .topBarTrailing) {
        GenreMenu(feed: feed, genre: $genre)
      }
    }
    .task(id: selection) {
      await feed.open(path: CatalogRoute.catalogPath(kind: kind, genre: genre), genre: genre)
    }
    .task(id: feed.issue) {
      guard feed.issue != nil else { return }
      for seconds in [2, 6, 16, 45, 60, 60, 60, 60] {
        do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
        guard feed.issue != nil else { return }
        await feed.retry()
      }
    }
    .refreshable {
      await feed.open(path: CatalogRoute.catalogPath(kind: kind, genre: genre), genre: genre, force: true)
    }
  }
}

struct CollectionsScreen: View {
  @Environment(Preferences.self) private var prefs
  let feed: Feed
  private var genres: [Link] {
    Link.distinctGenres(feed.tags + Link.catalogGenres)
  }
  var body: some View {
    let _ = prefs.language
    ScrollView(.vertical, showsIndicators: true) {
      LazyVGrid(
        columns: Array(repeating: GridItem(.flexible(), spacing: 10, alignment: .top), count: 3),
        spacing: 10
      ) {
        ForEach(genres) { genre in
          NavigationLink(value: CategoryRoute(genre: genre)) {
            GenreCover(genre: genre, posters: feed.cards.filter { Kind.all.matches($0, genre: genre) }.compactMap(\.poster)).aspectRatio(0.78, contentMode: .fit)
              .overlay(alignment: .bottomLeading) {
                Text(genre.localizedGenre).font(AppType.title).lineLimit(2)
                  .multilineTextAlignment(.leading).foregroundStyle(.white)
                  .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                  .background {
                    LinearGradient(
                      colors: [.clear, .black.opacity(0.82)], startPoint: .top, endPoint: .bottom)
                  }
              }
              .clipShape(.rect(cornerRadius: 12))
          }.buttonStyle(PressStyle())
        }
      }.padding(.horizontal, 16)
    }
    .contentMargins(.top, 12, for: .scrollContent)
    .contentMargins(.bottom, 96, for: .scrollContent)
    .navigationTitle(t("Rinkiniai", "Collections"))
    .navigationBarTitleDisplayMode(.inline)
  }
}

struct GenreCover: View {
  let genre: Link
  let posters: [URL]
  @State private var image: UIImage?
  private static let photos: [String: String] = [
    "anime": "1578632767115-351597cf2477",
    "biografiniai": "1500648767791-00dcc994a43e",
    "animaciniai": "1612036782180-6f0b6cd846fe",
    "dokumentiniai": "1478720568477-152d9b164e26",
    "dramos": "1507924538820-ede94a04019d",
    "fantastiniai": "1518709268805-4e9042af9f23",
    "istoriniai": "1552832230-c0197dd311b5",
    "kariniai": "1579912437766-7896df6d3cd3",
    "komedijos": "1527224857830-43a7acc85260",
    "kriminaliniai": "1453873531674-2151bcd01707",
    "mistiniai": "1505635552518-3448ff116af3",
    "moksliniai": "1451187580459-43490279c0fa",
    "nuotykiai": "1503220317375-aaad61436b1b",
    "romantiniai": "1516589178581-6cd7833ae3b2",
    "siaubo": "1509248961158-e54f6934749c",
    "trileriai": "1478760329108-5c3ed9d495a0",
    "veiksmo": "1509347528160-9a9e33742cdb",
    "muzikiniai": "1511671782779-c97d3d27a1d4",
    "seimai": "1511895426328-dc8714191300",
    "sportas": "1461896836934-ffe607ba8211",
    "vesternai": "1509316785289-025f5b846b35",
    "dokumentika": "1478720568477-152d9b164e26",
  ]
  private var url: URL? {
    guard let photo = Self.photos[genre.genreKey] else { return nil }
    return URL(string: "https://images.unsplash.com/photo-" + photo + "?w=600&q=85&auto=format&fit=crop")
  }
  var body: some View {
    Rectangle().fill(Color.black)
      .overlay {
        if let image {
          Image(uiImage: image).resizable().scaledToFill()
        } else {
          let hue = Double(genre.genreKey.utf8.reduce(0) { ($0 * 31 + Int($1)) % 360 }) / 360
          LinearGradient(colors: [Color(hue:hue, saturation:0.68, brightness:0.78),
             Color(hue:(hue+0.12).truncatingRemainder(dividingBy:1), saturation:0.9, brightness:0.28)],
             startPoint:.topTrailing, endPoint:.bottomLeading)
            .overlay {
              Image(systemName: "film.stack.fill").font(.largeTitle).foregroundStyle(.white.opacity(0.7))
            }
        }
      }
      .clipped()
      .task(id: genre.id + (posters.first?.absoluteString ?? "")) {
        let options = [genre.photo, url].compactMap { $0 } + Array(posters.prefix(3))
        for candidate in options {
          if let cached = Images.shared.cached(candidate, hero: false) { image = cached; return }
        }
        for candidate in options {
          if Task.isCancelled { return }
          if let loaded = await Images.shared.image(candidate, hero: false), !Task.isCancelled {
            image = loaded
            return
          }
        }
      }
      .accessibilityLabel(genre.name)
  }
}
