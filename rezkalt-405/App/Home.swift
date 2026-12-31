import SwiftUI

struct Home: View {
  var catalog = false
  @State private var root: Feed
  @State private var movies = Feed()
  @State private var shows = Feed()
  @State private var popular = Feed()
  private var feed: Feed {
    switch kind {
    case .all: return root
    case .films: return movies
    case .shows: return shows
    case .popular: return popular
    }
  }
  @State private var kind: Kind
  init(catalog: Bool = false, root: Feed? = nil) {
    _root = State(initialValue: root ?? Feed())
    self.catalog = catalog
    _kind = State(initialValue: catalog ? .all : Kind(rawValue: Preferences.shared.startup) ?? .all)
  }
  @Environment(Preferences.self) private var settings
  @State private var genre: Link?
  @Environment(\.scenePhase) private var phase
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    let _ = settings.language
    ScrollView(.vertical, showsIndicators: true) {
      LazyVStack(alignment: .leading, spacing: 14) {
        if !catalog && genre == nil {
          // Keep the header height identical for every kind so switching
          // Naujausi/Populiariausi/Filmai/Serialai never collapses the
          // content above the strip and makes the scroll position jump.
          if !root.hero.isEmpty { Highlights(items: root.hero) }
          ContinueShelf()
        }
        filter
        Results(feed: feed, kind: kind, genre: genre, shelf: catalog ? nil : false)
          .transaction { $0.animation = nil }
      }.padding(.horizontal, 16).padding(.bottom, 96)
    }
    .navigationTitle(catalog ? t("Katalogas", "Catalog") : t("Pradžia", "Home"))
    .toolbar {
      if !catalog {
        ToolbarItem(placement: .topBarTrailing) {
          NavigationLink(value: HomeRoute.catalog) {
            Label(t("Katalogas","Catalog"), systemImage: "rectangle.stack.fill")
              .labelStyle(.iconOnly)
          }
        }
      }
    }
    .navigationBarTitleDisplayMode(.inline)
    .onChange(of: settings.startup) { _, value in if !catalog { kind = Kind(rawValue: value) ?? .all } }
    .refreshable { await reload(force: true) }
    .task(id: selection) { await reload() }
    .onChange(of: phase) { _, state in
      if state == .active && feed.issue != nil { Task { await reload(force: true) } }
    }
    .task(id: feed.issue) {
      guard feed.issue != nil else { return }
      for pause in [3, 8, 20, 45, 60, 60, 60, 60, 60, 60] {
        do { try await Task.sleep(for: .seconds(pause)) } catch { return }
        if phase != .active || feed.issue == nil { return }
        await feed.retry()
      }
    }
  }

  private var selection: String {
    "\(catalog)|\(kind.rawValue)|\(genre?.id ?? "")"
  }
  private var catalogPath: String {
    if kind == .popular { return "/popular/" }
    if genre == nil && kind == .all { return "/" }
    return CatalogRoute.catalogPath(kind: kind, genre: genre)
  }
  private func reload(force: Bool = false) async {
    await feed.open(path: catalogPath, genre: genre, force: force)
  }

  private var filter: some View {
    VStack(spacing: 7) {
      if catalog {
        HStack(spacing: 8) {
          GenreMenu(feed: feed, genre: $genre)
          Spacer(minLength: 4)
          NavigationLink(value: HomeRoute.collections) {
            Label(t("Rinkiniai", "Collections"), systemImage: "square.grid.2x2.fill")
              .font(AppType.action).lineLimit(1).minimumScaleFactor(0.85)
          }.buttonStyle(.glass)
        }
      }
      TypeBar(kind: $kind)
    }.animation(reduceMotion ? nil : .snappy, value: genre)
  }
}

struct TypeBar: View {
  @Binding var kind: Kind
  @Environment(Preferences.self) private var prefs
  @Environment(\.accessibilityReduceMotion) private var reduced
  @Environment(\.dynamicTypeSize) private var textSize
  private var order: [Kind] { [.all, .popular, .films, .shows] }
  private func name(_ item: Kind) -> String {
    switch item {
    case .all: return t("Naujausi", "Latest")
    case .popular: return t("Populiariausi", "Popular")
    case .films: return t("Filmai", "Movies")
    case .shows: return t("Serialai", "Series")
    }
  }
  private var position: Int { order.firstIndex(of: kind) ?? 0 }
  @State private var dragTranslation: CGFloat?
  @State private var dragStart: Int?

  var body: some View {
    let _ = prefs.language
    if textSize.isAccessibilitySize || textSize >= .xxLarge {
      Picker(t("Rodyti", "Show"), selection:$kind) {
        ForEach(order,id:\.rawValue) { item in Text(name(item)).tag(item) }
      }.pickerStyle(.menu).frame(maxWidth:.infinity,alignment:.leading)
    } else {
      GeometryReader { bounds in
        let width = bounds.size.width
        let segment = max((width - 6) / CGFloat(order.count), 1)
        // Anchor to where the drag started: live selection changes `kind`
        // (and thus `position`) mid-drag, and the capsule must not jump.
        let resting = CGFloat(dragStart ?? position) * segment
        // Drag-and-drop: capsule follows the finger, clamped to the bar;
        // selection commits live as it crosses segment centres.
        let offset = dragTranslation.map {
          min(max(resting + $0, 0), segment * CGFloat(order.count - 1))
        } ?? CGFloat(position) * segment
        let active = min(max(Int((offset / segment).rounded()), 0), order.count - 1)
        ZStack(alignment: .leading) {
          Capsule().fill(.thinMaterial)
            .overlay(Capsule().fill(.black.opacity(0.55)))
            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.18), lineWidth: 0.5))
            .frame(width: segment, height: 40)
            .offset(x: 3 + offset)
          HStack(spacing: 0) {
            ForEach(Array(order.enumerated()), id: \.element.rawValue) { index, item in
              Button {
                choose(item)
              } label: {
                Text(name(item))
                  .font(.caption.weight(.semibold)).lineLimit(1).allowsTightening(true).minimumScaleFactor(0.90)
                  .foregroundStyle(index == active ? Color.white : Color.primary.opacity(0.75))
                  .frame(maxWidth: .infinity, maxHeight: .infinity)
                  .contentShape(Capsule())
              }.buttonStyle(.plain).accessibilityAddTraits(item == kind ? .isSelected : [])
            }
          }.padding(3)
        }
        .background(Color.primary.opacity(0.08), in: .capsule)
        .glassEffect(.regular, in: .capsule)
        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.22), lineWidth: 0.5))
        .contentShape(Capsule())
        .scaleEffect(dragTranslation == nil ? 1 : 1.03)
        .animation(reduced ? nil : .snappy(duration: 0.22), value: kind)
        .gesture(
          // Horizontal-only drag with a minimum distance, so vertical
          // grid scrolling starting on the bar is never stolen and taps
          // on the segment buttons still work.
          DragGesture(minimumDistance: 12)
            .onChanged { value in
              guard abs(value.translation.width) > abs(value.translation.height) else {
                dragTranslation = nil
                dragStart = nil
                return
              }
              if dragStart == nil { dragStart = position }
              dragTranslation = value.translation.width
              let target = min(max(Int(((resting + value.translation.width) / segment).rounded()), 0), order.count - 1)
              if order[target] != kind { kind = order[target] }
            }
            .onEnded { value in
              let target = min(max(Int(((resting + value.translation.width) / segment).rounded()), 0), order.count - 1)
              if abs(value.translation.width) > abs(value.translation.height) {
                choose(order[target])
              }
              dragTranslation = nil
              dragStart = nil
            }
        )
      }.frame(height: 46)
        .accessibilityElement(children: .contain)
        .sensoryFeedback(.selection, trigger: kind)
    }
  }

  private func choose(_ next: Kind) {
    guard kind != next else { return }
    kind = next
  }
}

struct Highlights: View {
  let items: [Work]
  @Environment(Preferences.self) private var prefs
  @State private var highlighted = 0
  @State private var snapshot = [Work]()
  var body: some View {
    let _ = prefs.language
    Group {
      ForEach(Array((snapshot.isEmpty ? items : snapshot).prefix(1).enumerated()), id: \.element.id) { index, work in
        NavigationLink(value: TitleRoute(work: work)) {
          FeaturePicture(work:work).id(work.id)
            .overlay {
              LinearGradient(
                colors: [.clear, .black.opacity(0.55), .black.opacity(0.92)], startPoint: .center, endPoint: .bottom)
            }
            .overlay(alignment: .bottomLeading) {
              VStack(alignment: .leading, spacing: 4) {
                Text(work.primaryName(original: prefs.originalTitles)).font(AppType.section).lineLimit(2)
                if let year = work.displayYear { Text(year).font(AppType.detail) }
                if let country = work.country, !country.isEmpty {
                  Text(work.displayCountry ?? TileFacts.short(country)).font(AppType.detail)
                }
                if !work.localizedGenres.isEmpty { Text(work.localizedGenres).font(AppType.detail).lineLimit(1) }
                let rating = [work.score.map { "IMDb " + $0 }, work.age].compactMap { $0 }
                  .filter { !$0.isEmpty }.joined(separator: "   ·   ")
                if !rating.isEmpty { Text(rating).font(AppType.detail) }
              }.foregroundStyle(.white).padding(.horizontal, 18).padding(.bottom, 42)

            }.clipShape(.rect(cornerRadius: 26))
        }.buttonStyle(PressStyle()).contextMenu { WorkMenu(work: work) }.tag(index)
      }
    }.frame(height: 218)
      .onAppear { snapshot = items }
      .onChange(of: items.map(\.id)) { _, _ in
        snapshot = items
        highlighted = min(highlighted, max(0, items.count - 1))
      }

  }
}

struct Recommendations: View {
  @Environment(Preferences.self) private var prefs
  let items: [Work]
  var title: String? = nil
  var body: some View {
    let _ = prefs.language
    VStack(alignment: .leading, spacing: 10) {
      Text(title ?? t("Rekomenduojama žiūrėti", "Recommended")).font(AppType.section)
      ScrollView(.horizontal) {
        HStack(alignment: .top, spacing: 10) {
          ForEach(items) { item in
            Tile(work:item, fixedPosterWidth:112).frame(width:112,alignment:.topLeading)
          }
        }
      }.scrollIndicators(.hidden)
    }
  }
}

struct ContinueShelf: View {
  @Environment(Preferences.self) private var prefs
  @Environment(Library.self) private var library
  @Environment(Transfers.self) private var transfers
  @Environment(Theater.self) private var theater
  var body: some View {
    let _ = prefs.language
    let featured = library.data.recentCards
    if !featured.isEmpty {
      VStack(alignment: .leading, spacing: 10) {
        Text(t("Tęsti žiūrėjimą", "Continue watching")).font(AppType.section)
        ScrollView(.horizontal) {
          LazyHStack(spacing: 12) {
            ForEach(featured) { item in
              ZStack(alignment: .topTrailing) {
                Button { if !theater.preparing(item.key) { resume(item) } } label: {
                  Artwork(work: item.key.work).frame(width: 128, height: 185)
                    .overlay(alignment: .bottom) { progress(item) }
                    .overlay(alignment: .topLeading) {
                      if theater.preparing(item.key) {
                        ProgressView().controlSize(.small).tint(.white).scaleEffect(0.8)
                          .frame(width:26,height:26)
                          .glassEffect(.regular.tint(.black.opacity(0.52)),in:.circle)
                          .frame(width:48,height:48).allowsHitTesting(false)
                          .accessibilityLabel(t("Kraunama","Loading"))
                      }
                    }
                    .clipShape(.rect(cornerRadius: 16))
                }.buttonStyle(PressStyle())
                  .startHaptic(theater.preparing(item.key), weight: .light)
                  .accessibilityLabel(t("Tęsti ", "Resume ") + item.key.work.tileName(original: prefs.originalTitles))
                  .contextMenu {
                    NavigationLink(value: item.key.work) {
                      Label(t("Informacija", "Details"), systemImage: "info.circle")
                    }
                  }
                Button {
                  theater.cancel(item.key)
                  withAnimation(.snappy) { library.data.removeCard(item) }
                } label: {
                  Image(systemName: "xmark").font(.footnote.bold()).foregroundStyle(.white)
                    .frame(width: 30, height: 30).background(Color.black.opacity(0.65),in:.circle).glassEffect(
                      .regular.tint(.black.opacity(0.52)), in: .circle
                    )
                    .frame(width: 48, height: 48).contentShape(Rectangle())
                }.buttonStyle(PressStyle()).accessibilityLabel(
                  t("Pašalinti", "Remove") + " " + item.key.title)
              }
            }
          }
        }.scrollIndicators(.hidden)
        if let failure = theater.failure,
          featured.contains(where: { $0.id == failure.ticket.key.id })
        {
          Text(failure.reason.reason).font(.footnote)
        }
      }
    }
  }

  private func progress(_ item: Resume) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(item.key.work.primaryName(original: prefs.originalTitles)).font(.caption.weight(.semibold)).lineLimit(2).foregroundStyle(.white)
      Text(continueLabel(item)).font(.caption2.weight(.semibold)).monospacedDigit()
        .foregroundStyle(.white.opacity(0.85)).lineLimit(1).minimumScaleFactor(0.8)
      ProgressView(value: item.fraction).tint(.white)
    }.padding(9).background(.black.opacity(0.78))
  }

  private func continueLabel(_ item: Resume) -> String {
    guard item.length > item.time else { return History.clock(item.time) }
    let total = max(1,Int(ceil((item.length - item.time)/60)))
    let hours = total / 60
    let minutes = total % 60
    let prefix = hours > 0 ? "\(hours)" + t(" val. "," hr ") : ""
    let suffix = minutes > 0 ? "\(minutes) min." : ""
    let time = (prefix + suffix).trimmingCharacters(in:.whitespaces)
    return t("Liko " + time, time + " left")
  }

  private func resume(_ item: Resume) {
    let local = transfers.files.first { $0.id == item.id }?.url.map { Stream(url: $0) }
    theater.open(
      Ticket(
        key: item.key, episode: nil, source: local,
        server: local == nil ? Preferences.shared.server : nil),
      library: library)
  }
}
