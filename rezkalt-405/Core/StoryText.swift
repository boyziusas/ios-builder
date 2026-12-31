import Foundation

enum TitleSanitizer {
    static func clean(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let patterns = [
            #"(?i)^(watch|žiūrėti|ziureti)\s+"#,
            #"(?i)\s+(free|nemokamai)\s*$"#,
            #"(?i)\s*[|·-]\s*(žiūrėti|ziureti|watch|download|atsisiųsti).*$"#,
            #"(?i)\s+\(?online\)?\s*$"#,
            #"(?i)\s*\b(1080p|720p|2160p|4k|hd|fullhd|web[- ]?dl|webrip|bluray|bdrip|brrip|x26[45]|h\.?26[45])\b.*$"#,
            #"(?i)\s*\b\d[.,]\d\s*/\s*10\b.*$"#,
            #"(?i)\s*\((?:lietuvių|lietuviu|anglų|anglu|russian|english)\s+(?:įgarsinimas|igarsinimas|dub|subtitrai|subtitles)\)\s*$"#,
            #"\s{2,}"#,
        ]
        for pattern in patterns {
            text = text.replacingOccurrences(of: pattern, with: pattern == #"\s{2,}"# ? " " : "",
                                             options: .regularExpression)
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    static func plausible(_ raw: String) -> Bool {
        let text = clean(raw)
        guard text.count >= 2, text.count <= 140 else { return false }
        let lower = text.lowercased()
        if ["online", "žiūrėti nemokamai", "watch online", "download"].contains(lower) { return false }
        return text.range(of: #"[\p{L}\d]"#, options: .regularExpression) != nil
    }
}

enum StoryText {
    static func article(_ html:String) -> String? {
        // Prefer visible synopsis paragraphs over SEO descriptions and character-limited cards.
        let pattern = #"<(?:section|div|article)\b[^>]*(?:itemprop=['"]description['"]|class=['"][^'"]*\b(?:wp-content|full-text|fullstory|full-story|full-desc|full-texts|sinopsis|film-description|fdesc|ftext|full__text|full__desc|video-description|short-story__text)\b[^'"]*['"])[^>]*>(.*?)(?:</(?:div|article|section)>|<h[12]\b)"#
        let blocks = html.rows(pattern).prefix(8).map { row -> String in
            let body = row[1].replacingOccurrences(of:#"(?is)<(style|button|script|aside)\b.*?</\1>"#,with:"",options:.regularExpression)
            let paragraphs = body.rows(#"<p\b[^>]*>(.*?)</p>"#).map { $0[1].plain }.filter { !$0.isEmpty }
            return paragraphs.isEmpty ? body.plain : paragraphs.joined(separator:"\n\n")
        }
        let text = best(blocks.map { Optional($0) })
        return text.isEmpty ? nil : text
    }
    static func best(_ inputs:[String?], lithuanian:Bool = true) -> String {
        var value = ""
        var score = Int.min
        for input in inputs {
            guard var text = input?.trimmingCharacters(in:.whitespacesAndNewlines), !text.isEmpty else { continue }
            text = text.replacingOccurrences(of:#"(?i)^\s*(?:aprašymas|sinopsis|description|overview)\s*:\s*"#,with:"",options:.regularExpression)
            text = text.replacingOccurrences(of:#"(?i)\s*(?:\[\.{3}\]|(?:skaityti|rodyti)\s+daugiau|read more)\s*$"#,with:"",options:.regularExpression)
            if text.range(of:#"(?i)(žiūrėkite|žiūrėti|ziureti|ziurekite).{0,55}(nemokamai|online|be registracijos)|filmai online lietuviškai"#,options:.regularExpression) != nil { continue }
            // A card and its article can contain the same synopsis twice.
            if text.count >= 70 {
                let pivot = text.index(text.startIndex,offsetBy:text.count / 2)
                let left = String(text[..<pivot]).trimmingCharacters(in:.whitespacesAndNewlines)
                let right = String(text[pivot...]).trimmingCharacters(in:.whitespacesAndNewlines)
                if left == right { text = left }
            }
            // Boilerplate / SEO / field lists are not synopses, however long.
            if text.range(of:#"(?i)\b(registracij|prisijunkite|atsisiųskite|download now|watch online|streaming online|full movie online)\b"#,options:.regularExpression) != nil { continue }
            let fieldLabels = ["režisierius:", "director:", "aktoriai:", "cast:", "žanras:", "genre:", "šalis:", "country:", "metai:", "year:"]
            if fieldLabels.filter({ text.lowercased().contains($0) }).count >= 3 { continue }
            if lithuanian {
                let cyrillic = text.unicodeScalars.filter { (0x0400...0x04FF).contains($0.value) }.count
                if cyrillic > text.count / 3 { continue }
            }
            let lt = text.range(of:#"(?i)[ąčęėįšųūž]|\b(tačiau|kuris|kuri|ir|kad|jam|savo|apie)\b"#,options:.regularExpression) != nil
            let clipped = text.hasSuffix("...") || text.hasSuffix("…") || (text.count >= 140 && !".?!»“”\")".contains(text.last ?? " "))
            let languageBonus = lt == lithuanian && text.count >= 140 && !clipped ? 600 : 0
            let rank = min(9000,text.count) + languageBonus - (clipped ? 3000 : 0)
            if rank > score { score = rank; value = text }
        }
        return value
    }
}

enum Premiere {
    static func label(_ raw:String?,year:String?,lt:Bool) -> String? {
        let input = raw?.trimmingCharacters(in:.whitespacesAndNewlines) ?? ""
        let first = input.rows(#"^((?:18|19|20)\d{2})[-./](\d{1,2})[-./](\d{1,2})(?:\b|T)"#).first
        let reversed = input.rows(#"^(\d{1,2})[-./](\d{1,2})[-./]((?:18|19|20)\d{2})\b"#).first
        let y = first?[1] ?? reversed?[3] ?? input.take(#"^((?:18|19|20)\d{2})\b"#) ?? year
        guard let y, y.count == 4, let yearNumber = Int(y) else { return nil }
        let fallback = lt ? y + " m." : y
        guard let month = Int(first?[2] ?? reversed?[2] ?? ""), let day = Int(first?[3] ?? reversed?[1] ?? ""),
              (1...12).contains(month), (1...31).contains(day) else { return fallback }
        var cal = Calendar(identifier:.gregorian)
        cal.timeZone = TimeZone(secondsFromGMT:0)!
        let components = DateComponents(year:yearNumber,month:month,day:day)
        guard components.isValidDate(in:cal) else { return fallback }
        let names = lt ? ["sausio","vasario","kovo","balandžio","gegužės","birželio","liepos","rugpjūčio","rugsėjo","spalio","lapkričio","gruodžio"]
            : ["January","February","March","April","May","June","July","August","September","October","November","December"]
        let name = names[month-1]
        return lt ? "\(y) m. \(name) \(day) d." : "\(name) \(day), \(y)"
    }
}
