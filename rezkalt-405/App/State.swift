import AVFoundation
import SwiftUI

extension Preferences {
  var scheme: ColorScheme? { mode == "dark" ? .dark : mode == "light" ? .light : nil }
}

@MainActor
func t(_ lt: String, _ en: String) -> String {
  Preferences.shared.language == "en" ? en : lt
}

extension Problem {
  @MainActor var reason: String {
    switch self {
    case .indexTimeout: return t("Vaizdo indekso nepavyko perskaityti laiku. Bakstelėkite, kad kartotumėte.", "Video indexing timed out. Tap to retry.")
    case .timeout: return t("Serveris laiku neatsakė", "The server timed out")
    case .offline: return t("Nutrūko ryšys", "Connection lost")
    case .missing: return t("Šiame šaltinyje įrašo nerasta", "No matching video on this source")
    case .unavailable: return t("Serveris laikinai neatsako", "Server is temporarily unavailable")
    case .page: return t("Serveris grąžino nepilną puslapį", "Server returned an incomplete page")
    case .stream: return t("Nepavyko atverti vaizdo srauto", "Unable to open the video stream")
    case .verification: return t("Šaltinis reikalauja žmogaus patvirtinimo. Rinkitės kitą šaltinį.", "This source requires human verification. Choose another source.")
    case .blocked: return t("Serveris atmetė užklausą", "The server declined the request")
    case .codec: return t("Įrašo nepavyko iššifruoti arba konvertuoti. Patikrinkite kodeką ir failo vientisumą.", "The video could not be decoded or converted. Check the codec and file integrity.")
    case .noSpace: return t("Nepakanka vietos vaizdo kopijai.", "Not enough space for a compatible copy.")
    case .file: return t("Failo nepavyko atverti arba įrašyti", "Unable to open or save the file")
    case .captions: return t("Patikrinkite SRT arba VTT failą", "Check the SRT or VTT file")
    }
  }
}

// Immediate, tactile response for the cards and buttons the app draws itself.
struct PressStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    PressedContent(configuration: configuration)
  }
  private struct PressedContent: View {
    let configuration: ButtonStyleConfiguration
    @Environment(\.accessibilityReduceMotion) var reduced
    var body: some View {
      configuration.label
        .scaleEffect(configuration.isPressed && !reduced ? 0.965 : 1)
        .opacity(configuration.isPressed ? 0.78 : 1)
        .animation(.spring(response: 0.24, dampingFraction: 0.74), value: configuration.isPressed)
    }
  }
}

extension View {
  // One tap the moment something starts loading.
  func startHaptic(_ active: Bool, weight: SensoryFeedback.Weight) -> some View {
    sensoryFeedback(trigger: active) { _, now -> SensoryFeedback? in
      now ? SensoryFeedback.impact(weight: weight) : nil
    }
  }
  func successHaptic(count: Int) -> some View {
    sensoryFeedback(trigger: count) { old, new -> SensoryFeedback? in
      new > old ? SensoryFeedback.success : nil
    }
  }
}

extension Link {
  @MainActor var localizedGenre: String { GenreLabels.label(name,english:Preferences.shared.language == "en") }
}
extension Work {
  @MainActor var displayCountry: String? {
    country.map { GenreLabels.country($0,english:Preferences.shared.language == "en") }
  }
  @MainActor var localizedGenres:String {
    genres.prefix(3).map(\.localizedGenre).joined(separator:"  ·  ")
  }
  @MainActor var localizedSubline:String {
    [displayCountry,displayYear,genres.first?.localizedGenre,score.flatMap { FilmIndex.rating($0) }.map { "IMDb " + $0 },
     Publication.certificate(age)].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator:", ")
  }
}
