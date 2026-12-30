import SwiftUI

struct EpisodeSchedule: View {
  let work: Work
  let selected: Int
  let available: [Episode]
  let choose: (Int) -> Void
  @Environment(Preferences.self) private var prefs
  @State private var dates = [AirDate]()
  @State private var expanded = false
  private var heading: String { t("Serijų tvarkaraštis","Episodes schedule") }
  private var current: [AirDate] { dates.filter { $0.season == (work.seasonNumber ?? 1) } }

  var body: some View {
    VStack(alignment:.leading,spacing:9) {
      if !current.isEmpty {
        Button { expanded = true } label: {
          HStack(spacing:8) {
            Text(heading)
            Image(systemName:"chevron.right").font(.body.bold())
          }.font(.headline.weight(.semibold)).frame(minHeight:38)
        }.buttonStyle(.plain)
        ForEach(current.prefix(5)) { item in row(item) }
      } else {
        Text(t("Serijos","Episodes")).font(.headline.weight(.semibold))
      }
    }.frame(maxWidth:.infinity,alignment:.leading)
      .task(id:work.imdbKey ?? work.id) {
        let fetched = await TitleDirectory.shared.entry(work)
        if !Task.isCancelled { dates = fetched?.schedule ?? [] }
      }
      .sheet(isPresented:$expanded) {
        NavigationStack {
          List(dates) { item in row(item) }
            .listStyle(.plain)
            .navigationTitle(heading).navigationBarTitleDisplayMode(.inline)
            .toolbar {
              ToolbarItem(placement:.confirmationAction) {
                Button(t("Uždaryti","Done")) { expanded = false }
              }
            }
            .modifier(MiniGlassSheet(height: 460))
        }
      }
  }

  private func row(_ item: AirDate) -> some View {
    let pickable = item.season == (work.seasonNumber ?? 1) && available.contains { $0.number == item.episode }
    return Button {
      choose(item.episode)
      expanded = false
    } label: {
      HStack(spacing:7) {
        VStack(alignment:.leading,spacing:3) {
          Text(t("\(item.season) sezonas, \(item.episode) serija","Season \(item.season), episode \(item.episode)"))
            .font(.subheadline.weight(.medium)).lineLimit(1).minimumScaleFactor(0.78)
          if let name = item.name { Text(name).font(.footnote).foregroundStyle(.secondary).lineLimit(1) }
        }
        Spacer(minLength:2)
        Text(Premiere.label(item.date,year:nil,lt:prefs.language != "en") ?? item.date)
          .font(.footnote.weight(.medium)).lineLimit(1).minimumScaleFactor(0.76)
      }.frame(minHeight:44).contentShape(Rectangle())
    }.buttonStyle(.plain).disabled(!pickable)
      .accessibilityAddTraits(pickable && item.episode == selected ? .isSelected : [])
  }
}

struct FranchiseList: View {
  let work: Work
  @State private var parts = [Work]()
  var body: some View {
    VStack(alignment:.leading,spacing:0) {
      if parts.count > 1 {
        Text(t("Visos franšizės dalys","All franchise parts"))
          .font(.headline.weight(.semibold)).padding(.top,6).padding(.bottom,9)
        ForEach(Array(parts.enumerated()),id:\.element.id) { index,item in
          if index > 0 { Divider().padding(.horizontal,16) }
          if item.imdbKey == work.imdbKey {
            label(work,position:parts.count-index,current:true)
          } else {
            NavigationLink(value:item) {
              label(item,position:parts.count-index,current:false)
            }.buttonStyle(.plain)
          }
        }
      }
    }.task(id:work.imdbKey) {
      guard let imdb = work.imdbKey else { return }
      let list = await DetailDirectory.franchise(work,imdb:imdb)
      if !Task.isCancelled { parts = list }
    }
  }

  private func label(_ part:Work,position:Int,current:Bool) -> some View {
    HStack(spacing:9) {
      Text(String(position)).monospacedDigit()
      Text(part.showName).lineLimit(1).foregroundStyle(current ? Color.primary : Color.secondary)
      Spacer(minLength:3)
      VStack(alignment:.trailing,spacing:1) {
        if let year = part.displayYear { Text(year).font(.caption).foregroundStyle(.secondary) }
        if let score = part.score, part.ratingFraction != nil {
          HStack(spacing:4) {
            Text(score)
            Image(systemName:"star.fill")
          }.foregroundStyle(.green).font(.caption.weight(.semibold))
        }
      }
    }.font(.subheadline.weight(.medium)).frame(minHeight:44).contentShape(Rectangle())
  }
}
