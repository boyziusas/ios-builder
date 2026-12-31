import SwiftUI

struct StreamInfo: View {
  let facts: Facts
  var body: some View {
    VStack(spacing: 10) {
      if let quality = facts.quality {
        LabeledContent(t("Kokybė", "Quality"), value: quality)
      }
      if !facts.voices.isEmpty {
        LabeledContent(t("Įgarsinimas", "Audio"), value: facts.voices.joined(separator: ", "))
      }
      if !facts.captions.isEmpty {
        LabeledContent(t("Subtitrai", "Subtitles"), value: facts.captions.joined(separator: ", "))
      }
    }.font(.subheadline).foregroundStyle(.primary, .secondary)
  }
}

struct CategoryLinks: View {
  @Environment(Preferences.self) private var prefs
  let work: Work
  var centered = true

  private func chip(_ title: String, route: CategoryRoute) -> some View {
    NavigationLink(value: route) {
      HStack(spacing: 4) {
        Text(title).font(.footnote.weight(.medium))
        Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold))
      }
      .lineLimit(1).fixedSize(horizontal: true, vertical: false)
      .padding(.horizontal, 11).padding(.vertical, 7)
      .background(Color.primary.opacity(0.09), in: Capsule())
      .frame(minHeight: 46).contentShape(Rectangle())
    }.buttonStyle(PressStyle())
  }

  var body: some View {
    let _ = prefs.language
    ScrollView(.horizontal) {
      HStack(spacing: 7) {
        chip(
          work.series ? t("Serialai", "Series") : t("Filmai", "Movies"),
          route: CategoryRoute(kind: work.series ? .shows : .films))
        ForEach(work.genres) { genre in
          chip(genre.localizedGenre, route: CategoryRoute(kind: work.series ? .shows : .films, genre: genre))
        }
      }.padding(.horizontal, centered ? 16 : 0)
    }.scrollIndicators(.hidden).frame(minHeight: 46)
      .defaultScrollAnchor(centered ? .center : .leading, for: .alignment)
  }
}

struct MovieFacts: View {
  let work: Work
  let minutes: Int?
  var loading = false
  @Environment(Preferences.self) private var prefs
  @Environment(\.dynamicTypeSize) private var type
  var body: some View {
    let _ = prefs.language
    let layout =
      type.isAccessibilitySize
      ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(alignment: .top, spacing: 5))
    let rating = Publication.certificate(work.age)?.components(separatedBy:" · ")
    layout {
      FactCell(name: "IMDb",
               value: work.ratingFraction == nil ? (loading ? "…" : t("Nėra duomenų","Not available")) : (work.score ?? "…"),
               fraction: work.ratingFraction, votes: prefs.showVotes ? work.votes : nil)
      if work.kinoScore != nil {
        FactCell(name:"KinoPoisk",value:work.kinoScore ?? "…",
                 fraction:work.kinoScore.flatMap { Double($0) }.map { $0 / 10 })
      }
      FactCell(name:t("Trukmė","Duration"),value:minutes.flatMap { $0 > 0 ? String($0) : nil } ?? t("Nėra duomenų","Not available"),
               footnote:minutes == nil ? nil : t("Minutės","Minutes"))
      FactCell(name:t("Amžius","Age"),value:rating?.last ?? (loading ? "…" : t("Nėra duomenų","Not available")),
               footnote:rating?.count == 2 ? rating?.first : nil)
    }.frame(maxWidth: .infinity, minHeight: 52)
  }
}

struct FactCell: View {
  let name: String
  let value: String
  var fraction: Double?
  var votes: Int?
  var footnote: String?
  var body: some View {
    VStack(spacing: 5) {
      Text(name).font(AppType.detail)
      HStack(spacing: 3) {
        Text(value).font(value.count > 8 ? .caption.weight(.semibold) : .title3.weight(.semibold)).monospacedDigit()
        if let votes {
          Text("(" + votes.formatted(.number.notation(.compactName)) + ")").font(.caption2).foregroundStyle(.secondary)
        }
      }.lineLimit(2).multilineTextAlignment(.center).minimumScaleFactor(0.85)
      if fraction != nil {
        stars.foregroundStyle(.gray).frame(height:12).overlay(alignment:.leading) {
          stars.foregroundStyle(.yellow).mask(alignment: .leading) {
            GeometryReader { geo in
              Rectangle().frame(width: geo.size.width * CGFloat(min(1,max(0,fraction ?? 0))))
            }
          }
        }.accessibilityHidden(true)
      } else if let footnote {
        Text(footnote).font(.caption2.weight(.medium)).lineLimit(1).minimumScaleFactor(0.8)
          .foregroundStyle(.primary)
      } else {
        Color.clear.frame(height: 12)
      }
    }.frame(maxWidth: .infinity)
      .accessibilityElement(children: .combine)
  }

  private var stars: some View {
    HStack(spacing: 1) {
      ForEach(0..<5, id: \.self) { _ in Image(systemName: "star.fill") }
    }.font(.system(size: 10))
  }
}

struct DetailText: View {
  @Environment(Preferences.self) private var prefs
  let record: Record
  let facts: Facts
  var directory:PublishedFacts? = nil
  private var loaded: Bool { !record.episodes.isEmpty || record.metadataOnly == true }

  var body: some View {
    let _ = prefs.language
    VStack(alignment: .leading, spacing: 12) {
      let titles = record.work.displayLines
      if titles.count > 1 {
        let primary = record.work.primaryName(original:prefs.originalTitles)
        Text(titles.filter { $0 != primary }.joined(separator:" / "))
          .font(.subheadline).foregroundStyle(.secondary)
          .fixedSize(horizontal:false,vertical:true)
      }
      if !record.cast.isEmpty || directory?.cast.isEmpty == false {
        CastStrip(initial:record.cast,directory:directory)
      } else if !loaded {
        Color.clear.frame(minHeight: 128)
      }
      if facts.quality != nil || !facts.voices.isEmpty || !facts.captions.isEmpty {
        StreamInfo(facts: facts)
        .padding(.horizontal, 16).padding(.vertical, 8)
        .background(Color(.systemBackground), in: .rect(cornerRadius: 18))
        .overlay(
          RoundedRectangle(cornerRadius: 18)
            .strokeBorder(Color.primary.opacity(0.18), lineWidth: 0.5))
      }
    }
  }
}

struct Synopsis: View {
  @Environment(Preferences.self) private var prefs
  let text: String
  let record: Record
  var loaded = true
  var body: some View {
    NavigationLink(value:record) {
      VStack(alignment:.leading,spacing:4) {
        Text(verbatim:text).font(AppType.reading).lineSpacing(3).lineLimit(4)
          .fixedSize(horizontal:false,vertical:true)
          .multilineTextAlignment(.leading)
          .frame(maxWidth:.infinity,alignment:.leading)
        if text.count > 85 {
          HStack {
            Spacer(minLength:0)
            Text(t("Daugiau","More")).font(AppType.title)
            Image(systemName:"chevron.right").font(.caption2.weight(.semibold))
          }.foregroundStyle(.secondary)
        }
      }.contentShape(Rectangle())
    }.buttonStyle(.plain)
  }

}

struct CastStrip: View {
  @Environment(Preferences.self) private var prefs
  let initial:[Link]
  let directory:PublishedFacts?
  var body: some View {
    let _ = prefs.language
    let people = FilmIndex.merge(initial,directory?.cast ?? [])
    VStack(alignment: .leading, spacing: 12) {
      NavigationLink(value:CastRoute(initial:initial,directory:directory)) {
        HStack(spacing:6) {
          Text(t("Aktoriai", "Cast")).font(AppType.section)
          if directory?.loading == true { ProgressView().controlSize(.small) }
          Spacer(minLength:6)
          Text(t("Visi","All") + " (" + String(people.count) + ")").font(AppType.title)
          Image(systemName:"chevron.right").font(.caption.weight(.semibold))
        }.contentShape(Rectangle()).frame(minHeight:40)
      }.buttonStyle(PressStyle())
      ScrollView(.horizontal) {
        LazyHStack(alignment: .top, spacing: 12) {
          ForEach(people) { person in
            NavigationLink(value: person) { ActorCard(person: person) }.buttonStyle(PressStyle())
          }
        }
      }.scrollIndicators(.hidden)
    }
    .task(id: people.map(\.path)) { People.prefetch(people) }
  }
}

struct PersonAvatar: View {
  let size: CGFloat
  let person: Link
  @State private var picture: UIImage?
  var body: some View {
      Circle().fill(Color.primary.opacity(0.06)).frame(width:size, height:size)
        .overlay {
          if let picture {
            Image(uiImage: picture).resizable().scaledToFill()
          } else {
            Text(person.initials).font(.system(size:size*0.30,weight:.medium))
          }
        }.clipShape(.circle).accessibilityHidden(true)
      .task(id: person) {
        picture = nil
        let image = await Self.resolvedPhoto(person)
        if !Task.isCancelled { picture = image }
      }
  }

  static func resolvedPhoto(_ person:Link) async -> UIImage? {
    if let photo = person.photo, let loaded = await Images.shared.image(photo,hero:false,portrait:true) { return loaded }
    guard !Task.isCancelled else { return nil }
    let candidates = await PeopleCache.shared.list(person.name).filter {
      person.path.hasPrefix("person/nm") ? $0.path == person.path : MediaName.key($0.name) == MediaName.key(person.name)
    }
    if candidates.count == 1, let photo = candidates.first?.photo, photo != person.photo,
       let loaded = await Images.shared.image(photo,hero:false,portrait:true) { return loaded }
    guard !Task.isCancelled, let wiki = await PortraitCache.shared.load(person.name) else { return nil }
    return await Images.shared.image(wiki,hero:false,portrait:true)
  }
}

struct ActorCard: View {
  let person: Link
  var body: some View {
    VStack(spacing: 8) {
      PersonAvatar(size:76,person:person)
      Text(person.name).multilineTextAlignment(.center).font(.footnote.weight(.medium))
        .lineLimit(2,reservesSpace:true)
    }.frame(width: 100,alignment:.top)
  }
}

struct ExtendedInfo: View {
  @Environment(Preferences.self) private var prefs
  let record: Record
  @State private var extra: Extras?
  @State private var moreFacts = Publication()
  @State private var complete: Record?
  @State private var directory:PublishedFacts?
  private var id:String? { ScreenMetadata.explicitID(record.work) ?? record.imdbID ?? complete?.imdbID ?? metadata?.imdb }
  @State private var metadata: ScreenMetadata?
  private var text: String {
    StoryText.best([complete?.synopsis,extra?.summary,record.synopsis,record.work.summary,metadata?.summary],lithuanian:prefs.language != "en")
  }
  var body: some View {
    let _ = prefs.language
    ScrollView(.vertical, showsIndicators: true) {
      VStack(alignment: .leading, spacing: 12) {
        let names = record.work.displayLines
        Text(names.first ?? record.work.showName).font(AppType.heading).fixedSize(horizontal:false,vertical:true)
        if names.count > 1 {
          Text(names.dropFirst().joined(separator:" · ")).font(.subheadline)
            .foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
        }
        CategoryLinks(work: record.work, centered: false)
        if !text.isEmpty {
          Divider()
          Text(verbatim:text).font(AppType.reading).lineLimit(nil).fixedSize(horizontal:false,vertical:true)
            .lineSpacing(3).textSelection(.enabled).padding(.vertical,6)
        }
        Divider()
        Text(t("Informacija", "Information")).font(AppType.section).accessibilityAddTraits(.isHeader)
        field(t("Trukmė", "Duration"), (record.minutes ?? record.work.runtime ?? moreFacts.minutes).map { String($0) + " min" } ?? t("Nežinoma","Unknown"))
        field("IMDb",directory?.imdb?.score ?? metadata?.score ?? record.work.score)
        field("KinoPoisk",directory?.kino?.score ?? record.work.kinoScore)
        field(t("Amžiaus cenzas", "Age rating"), Publication.preferred([directory?.imdb?.age,record.work.age,moreFacts.age,metadata?.age,directory?.kino?.age]))
        field(t("Šalis", "Country"), record.work.country ?? metadata?.country)
        field(t("Žanras","Genre"),record.work.genres.map(\.localizedGenre).joined(separator:", "))
        field(t("Išleidimo data", "Release date"), Premiere.label(metadata?.release ?? complete?.work.release ?? record.work.release,year:record.work.displayYear,lt:prefs.language != "en"))
        people(t("Režisierius", "Director"), record.directors ?? [])
        let mergedCast = FilmIndex.merge(record.cast,complete?.cast ?? [])
        if !mergedCast.isEmpty || directory?.cast.isEmpty == false {
          Divider()
          CastStrip(initial:mergedCast,directory:directory)
        }
      }.frame(maxWidth:740,alignment:.leading).padding(20).font(.body).frame(maxWidth:.infinity)
    }.navigationBarTitleDisplayMode(.inline).navigationTitle(t("Daugiau", "More"))
      .task(id:id) {
        guard !record.work.path.hasPrefix("local/") else { return }
        directory = PublishedFacts.item(id,series:record.work.series)
      }
      .task(id:record.work.id) {
        moreFacts = Publication.saved(record.work)
        let result = await PublicationIndex.shared.lookup(record.work)
        if !Task.isCancelled { moreFacts = result }
      }
      .task(id: record.work.id) {
        async let lookup = TitleDirectory.shared.entry(record.work)
        if let item = try? await Catalog.shared.details(record.work), !Task.isCancelled { complete = item }
        let value = await lookup
        if !Task.isCancelled { metadata = value }
      }
      .task(id: MovieExtras.key(record.work)) {
        let value = await MovieExtras.shared.lookup(record.work)
        if !Task.isCancelled { extra = value }
      }
  }
  @ViewBuilder private func field(_ label: String, _ value: String?) -> some View {
    if let value, !value.isEmpty {
      ViewThatFits(in:.horizontal) {
        HStack(alignment:.firstTextBaseline,spacing:16) {
          Text(label).font(AppType.reading).foregroundStyle(.secondary).fixedSize()
          Spacer(minLength:0)
          Text(value).font(AppType.fact).fixedSize()
        }
        VStack(alignment:.leading,spacing:4) {
          Text(label).font(AppType.reading).foregroundStyle(.secondary)
          Text(value).font(AppType.fact).fixedSize(horizontal:false,vertical:true)
        }
      }.padding(.vertical,2)
    }
  }
  @ViewBuilder private func people(_ label: String, _ links: [Link]) -> some View {
    if !links.isEmpty {
      Divider()
      Text(label).font(AppType.section)
      ScrollView(.horizontal,showsIndicators:false) {
        LazyHStack(alignment:.top,spacing:14) {
          ForEach(links) { link in
            NavigationLink(value:link) { ActorCard(person:link) }.buttonStyle(PressStyle())
          }
        }
      }
    }
  }
}
