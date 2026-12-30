import Foundation

enum Programme {
  private static let auxiliary =
    #"(?:^|[^a-z0-9])(ad|ads|adv|adserver|adservice|adslot|adunit|adtag|adroll|adbreak|adplayer|advideo|adframe|adcontainer|advert(?:s|ising|isements?)?|adverts?|banner|ima-ad|ima-sdk|vast\d*|vpaid|vmap|pre[-_]?roll|mid[-_]?roll|post[-_]?roll|popunder|popup|sponsor(?:ed)?|promo(?:tion)?|reklam(?:a|os|u|ą)?|teaser|anons(?:as)?|trailer[s]?|preview|sample|tracking|tracker|pixel|outstream)(?:[^a-z0-9]|$)"#
  private static let thirdParty = [
    "doubleclick.net", "googleadservices.com", "googlesyndication.com", "googletagmanager.com",
    "adnxs.com", "adform.net", "popads.net", "popcash.net", "exoclick.com",
    "youtube.com", "youtube-nocookie.com", "youtu.be", "googlevideo.com"
  ]

  static func auxiliaryLabel(_ text: String) -> Bool {
    text.take(auxiliary) != nil
  }

  static func allowed(_ url: URL) -> Bool {
    guard url.scheme == "https", url.user == nil, url.password == nil, let host = url.host?.lowercased(),
      !thirdParty.contains(where: { host == $0 || host.hasSuffix("." + $0) }),
      !auxiliaryLabel(host)
    else { return false }
    if CatalogRoute.allowed(url) && (url.path.hasPrefix("/filmas/") || url.path.hasPrefix("/serialai/"))
      && url.pathExtension.isEmpty { return true }
    guard !auxiliaryLabel(url.path.removingPercentEncoding ?? url.path) else { return false }
    for field in URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [] {
      let name = field.name.lowercased()
      if auxiliaryLabel(name) && !["0", "false", "off"].contains(field.value?.lowercased() ?? "") {
        return false
      }
      if ["type","slot","tag","kind","mode","zone","format","placement","role","src","url","file"].contains(name),
        let value = field.value, auxiliaryLabel(value) { return false }
    }
    return true
  }

  static func playerTag(_ tag: String) -> Bool {
    let labels = ["id", "class", "name", "title", "aria-label", "data-type", "data-role"]
      .compactMap { tag.attr($0) }.joined(separator: " ")
    if auxiliaryLabel(labels) { return false }
    for dimension in ["width","height"] {
      if let value = tag.attr(dimension), let size = Int(value), size <= 2 { return false }
    }
    return true
  }

  static func duration(_ seconds: Double, for work: Work) -> Bool {
    guard seconds.isFinite, seconds > 0 else { return false }
    guard let minutes = work.runtime, (1...1440).contains(minutes) else {
      return seconds >= (work.series ? 90 : 240)
    }
    let expected = Double(minutes) * 60
    let minimum = work.series
      ? min(300, expected * 0.35)
      : min(max(240, expected * 0.35), expected * 0.8)
    return seconds >= max(45, minimum) && seconds <= expected * 1.6 + 60
  }

  static func content(in markup: String) -> String {
    var value = markup
    for pattern in [
      #"(?is)<!--.*?-->"#,
      #"(?is)<(div|section|aside|video|figure|article|script)\b[^>]*\s(?:class|id|data-role|data-type)\s*=\s*['"](?:[^'"]*?[^a-z0-9])?(?:ads?|advert\w*|adslot|adserver|adplayer|adcontainer|banner|reklama|vpaid|preroll|midroll|postroll|trailer|promo|preview|sponsored)(?:[^a-z0-9][^'"]*)?['"][^>]*>.*?</\1\s*>"#,
      #"(?i)\b(?:advertising|ads?|adconfig|adbreaks?|preroll|postroll|midroll|vast|vpaid|promo|trailer|preview|banner)["']?\s*[:=]\s*(?:\{(?:[^{}]|\{[^{}]*\})*\}|\[(?:[^\[\]]|\[[^\[\]]*\])*\]|["'][^"'<>]*["'])"#
    ] {
      value = value.replacingOccurrences(of: pattern, with: " ", options: .regularExpression)
    }
    return value
  }
}
