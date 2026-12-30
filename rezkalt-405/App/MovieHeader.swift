import SwiftUI
import UIKit

struct PlaybackActions: View {
  let key: PlayKey
  let starting: Bool
  let downloading: Bool
  let watch: () -> Void
  let download: (ViewingServer) -> Void
  let trailer: () -> Void
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(Theater.self) private var theater
  @Environment(Library.self) private var library
  @Environment(Transfers.self) private var transfers
  private var saved: Bool { library.data.saved.contains { $0.cardID == key.work.cardID } }
  private var file: Download? { transfers.files.first { $0.id == key.id } }
  private var preparing: Bool { starting || theater.preparing(key) }

  var body: some View {
    VStack(spacing: 9) {
      HStack(spacing: 8) {
        play
        bookmark
      }
      let layout = typeSize > .large ? AnyLayout(VStackLayout(spacing:8)) : AnyLayout(HStackLayout(spacing:8))
      layout {
        secondaryActions
        Button(action:trailer) {
          DetailButton(name:t("Treileris","Trailer"),symbol:"play.rectangle")
        }.buttonStyle(PressStyle())
      }
      if let issue = file?.issue {
        Label(issue.reason,systemImage:"exclamationmark.triangle")
          .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
      }
    }
  }

  private var play: some View {
    Button(action: watch) {
      let title = library.position(key) > 0 ? t("Tęsti", "Resume") : t("Žiūrėti", "Watch")
      HStack(spacing: 8) {
        Image(systemName: preparing ? "stop.fill" : "play.fill")
          .font(.system(size: 18,weight: .semibold)).accessibilityHidden(true)
        Text(preparing ? t("Atšaukti","Cancel") : title)
          .font(.system(.headline,weight:.semibold)).lineLimit(1).minimumScaleFactor(0.85)
      }
      .padding(.horizontal, 12).frame(maxWidth:.infinity,minHeight:54)
      .foregroundStyle(Color(uiColor:.systemBackground))
      .background(Color.primary, in: .rect(cornerRadius: 13))
      .contentShape(Rectangle())
    }.buttonStyle(PressStyle())
      .startHaptic(preparing, weight: .medium)
  }

  private var bookmark: some View {
    Button {
      withAnimation(.snappy) { library.data.toggle(key.work) }
    } label: {
      Image(systemName: saved ? "bookmark.fill" : "bookmark")
        .contentTransition(.symbolEffect(.replace))
        .font(.title3.weight(.medium)).frame(width: 54, height: 54)
        .foregroundStyle(Color(uiColor:.systemBackground))
        .background(Color.primary, in: .rect(cornerRadius: 13))
        .contentShape(Rectangle())
    }.buttonStyle(PressStyle()).accessibilityLabel(
      saved ? t("Pašalinti žymę", "Remove bookmark") : t("Žymė", "Bookmark"))
      .sensoryFeedback(.impact(weight: .light), trigger: saved)
  }

  @ViewBuilder private var secondaryActions: some View {
    if let file, file.issue == nil, file.running {
      let paused = file.paused == true
      Button { transfers.togglePause(file.id) } label: {
        DetailButton(
          name: paused ? t("Tęsti","Resume") :
            (file.progress.map { $0.formatted(.percent.precision(.fractionLength(0))) } ?? t("Ruošiama", "Preparing")),
          symbol: paused ? "play.fill" : "pause.fill")
      }.buttonStyle(PressStyle())
        .accessibilityLabel(paused ? t("Tęsti atsisiuntimą","Resume download") : t("Pristabdyti atsisiuntimą","Pause download"))
    } else if let file, file.issue == nil, file.url != nil {
      Button(action:watch) {
        DetailButton(name:t("Atsisiųsta","Downloaded"),symbol:"checkmark.circle")
      }.buttonStyle(PressStyle()).accessibilityHint(t("Leisti iš failo","Play offline"))
    } else {
      Button { download(.auto) } label: {
        DetailButton(
          name: downloading ? t("Atšaukti","Cancel") :
            (file?.issue == nil ? t("Atsisiųsti","Download") : t("Kartoti","Retry")),
          symbol: downloading ? "stop.fill" : (file?.issue == nil ? "icloud.and.arrow.down" : "arrow.clockwise"))
      }.buttonStyle(PressStyle())
        .accessibilityHint(t("Pasirinkite serverį, kokybę ir failo formatą","Choose server, quality and file format"))
    }
  }
}

struct DetailButton: View {
  let name: String
  let symbol: String
  var busy = false
  var body: some View {
    Label {
      Text(name)
    } icon: {
      if busy { ProgressView().controlSize(.small) } else { Image(systemName: symbol) }
    }.font(.body.weight(.medium))
      .lineLimit(1).minimumScaleFactor(0.82).padding(.horizontal, 6)
      .frame(maxWidth: .infinity, minHeight: 52)
      .foregroundStyle(.primary)
      .background(.ultraThinMaterial, in: .rect(cornerRadius: 12))
      .contentShape(Rectangle())
  }
}

struct DetailHeader<Actions: View>: View {
  let work: Work
  let posterKey:String
  @State private var showPoster = false
  @ViewBuilder let actions: () -> Actions
  @Environment(\.verticalSizeClass) private var vertical
  @Environment(\.colorScheme) private var theme
  @Environment(\.accessibilityReduceMotion) private var still
  @Environment(Preferences.self) private var prefs

  var body: some View {
    VStack(spacing: 0) {
      Color.clear.frame(maxWidth: 476)
        .aspectRatio(vertical == .compact ? 3.6 : 1.30, contentMode:.fit)
        .contentShape(Rectangle())
        .onLongPressGesture(minimumDuration:0.38,maximumDistance:14) { showPoster = true }
        .accessibilityElement(children:.ignore)
        .accessibilityLabel(t("Rodyti visą viršelį","View full poster"))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { showPoster = true }
        .sensoryFeedback(.impact(weight:.light),trigger:showPoster) { _, open in open }
        .fullScreenCover(isPresented:$showPoster) {
          PosterViewer(work:work,posterKey:posterKey)
        }
      VStack(spacing: 5) {
        Text(work.primaryName(original:prefs.originalTitles))
          .font(AppType.heading).lineLimit(3).minimumScaleFactor(0.85)
          .fixedSize(horizontal:false,vertical:true)
        let date = Premiere.label(work.release,year:work.displayYear,lt:prefs.language != "en")
        let detail = [work.genres.first?.name,date,work.country.map(TileFacts.short)].compactMap { $0 }
          .filter { !$0.isEmpty }.joined(separator:" • ")
        if !detail.isEmpty {
          Text(detail).font(AppType.detail)
            .foregroundStyle(.secondary).lineLimit(2)
        }
      }.foregroundStyle(.primary).multilineTextAlignment(.center).padding(.horizontal,18)
      CategoryLinks(work:work).padding(.top, 5)
      VStack(spacing: 8) { actions() }
        .frame(maxWidth: 338).padding(.horizontal, 24).padding(.top, 16).padding(.bottom, 16)
    }
    .frame(maxWidth: .infinity)
    .background {
      Artwork(work: work, hero:true, posterKey:posterKey)
        .overlay { fade }
        .visualEffect { effect, proxy in
          let y = still ? CGFloat.zero : max(0, proxy.frame(in: .scrollView).minY)
          let zoom = 1 + y / max(1, proxy.size.height)
          return effect.scaleEffect(x: zoom, y: zoom, anchor: .bottom)
        }
    }
  }

  private var fade: some View {
    let color = Color(uiColor:.systemBackground)
    return LinearGradient(
      stops: [
        .init(color: .black.opacity(0.28), location:0),
        .init(color: .clear, location:0.16),
        .init(color: .clear, location:0.37),
        .init(color: color.opacity(0.35), location:0.49),
        .init(color: color.opacity(0.86), location:0.60),
        .init(color: color, location:1)
      ], startPoint: .top, endPoint: .bottom)
  }
}

private struct PosterViewer: View {
  let work:Work
  let posterKey:String
  @Environment(\.dismiss) private var dismiss
  var body: some View {
    ZStack {
      Color.black.ignoresSafeArea()
      Artwork(work:work,hero:true,posterKey:posterKey,fit:true)
        .accessibilityLabel(work.showName)
    }
    .overlay(alignment:.topLeading) {
      Button { dismiss() } label: {
        Image(systemName:"xmark").font(.title3.weight(.semibold))
          .foregroundStyle(.white).frame(width:48,height:48)
          .background(.black.opacity(0.72),in:Circle())
          .overlay(Circle().strokeBorder(.white.opacity(0.28)))
          .contentShape(Circle())
      }.buttonStyle(PressStyle()).padding(16)
        .accessibilityLabel(t("Uždaryti","Close"))
    }
    .preferredColorScheme(.dark)
    .accessibilityAction(.escape) { dismiss() }
  }
}
