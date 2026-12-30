import Foundation

/// A verified title ID joins the same artwork, release and season data across screens.
struct ScreenMetadata: Sendable {
    typealias Row = [String:Any]
    let imdb:String
    var name:String?
    var poster:URL?
    var backdrop:URL?
    var country:String?
    var year:String?
    var genre:String?
    var summary:String?
    var runtime:Int?
    var age:String?
    var score:String?
    var release:String?
    var episodes = [Int:[Int]]()
    var schedule = [AirDate]()

    static func explicitID(_ work:Work) -> String? {
        if let direct = (work.imdbKey ?? work.path.split(separator:"/").last.map(String.init) ?? "").take(#"^(tt\d{7,10})$"#) { return direct }
        if work.series && ["simpsonai","the-simpsons","симпсоны"].contains(MediaName.key(work.showName)) { return "tt0096697" }
        return nil
    }
    static func safePoster(_ raw:String?) -> URL? {
        guard let raw, let url = URL(string:raw), url.scheme == "https",
              let host = url.host, url.user == nil, url.password == nil,
              ["metahub.space","tmdb.org","media-amazon.com","strem.io","cinemeta.live","tvmaze.com"].contains(where:{host == $0 || host.hasSuffix("."+$0)}) else { return nil }
        return url
    }
    static func numbers(_ rows:[Row]) -> [Int:[Int]] {
        var grouped = [Int:Set<Int>]()
        let precise = ISO8601DateFormatter()
        precise.formatOptions = [.withInternetDateTime,.withFractionalSeconds]
        let normal = ISO8601DateFormatter()
        let today = Date()
        for row in rows {
            guard let s = Int(FilmIndex.string(row["season"]) ?? ""), (1...999).contains(s),
                  let n = Int(FilmIndex.string(row["episode"] ?? row["number"]) ?? ""), (1...9999).contains(n) else { continue }
            if let id = row["id"] as? String, id.hasPrefix("tt"), id.contains(":"),
               !id.hasSuffix(":\(s):\(n)") { continue }
            if let date = (row["released"] ?? row["airstamp"] ?? row["airdate"]) as? String {
                let timestamp = date.count == 10 ? date + "T00:00:00Z" : date
                if let iso = precise.date(from:timestamp) ?? normal.date(from:timestamp), iso > today { continue }
            }
            grouped[s,default:[]].insert(n)
        }
        return grouped.mapValues { $0.sorted() }
    }

    func apply(_ original:Record, seed:Work) -> Record {
        var result = original
        if let linked = result.imdbID, linked != imdb { return result }
        result.imdbID = imdb
        result.work.imdbKey = imdb
        result.work.country = result.work.country ?? country
        result.work.poster = poster ?? seed.poster ?? result.work.poster
        result.work.runtime = result.work.runtime ?? runtime
        result.work.age = Publication.rating(result.work.age) ?? age
        result.work.score = score ?? result.work.score
        result.minutes = result.minutes ?? runtime
        result.work.year = year ?? result.work.year
        result.work.release = release ?? result.work.release
        result.work.englishName = result.work.englishName ?? name
        if result.work.genres.isEmpty, let genre, let tag = TileFacts.category(genre) ?? Cinemeta.category(genre) { result.work.genres = [tag] }
        result.synopsis = StoryText.best([original.synopsis,original.work.summary,summary])
        guard seed.series, !episodes.isEmpty else { return result }
        let order = episodes.keys.sorted()
        let selected = seed.seasonNumber ?? order.first ?? 1
        guard let valid = episodes[selected] else { return result }
        let matching = (original.work.seasonNumber ?? 1) == selected && original.work.cardID == seed.cardID
        let rows = matching ? original.episodes : []
        result.episodes = valid.map { n in
            rows.first { $0.number == n } ?? Episode(number:n,pages:[],origin:nil)
        }
        result.metadataOnly = result.episodes.isEmpty
        var root = result.work
        if root.id != seed.id {
            let enriched = root
            root = seed
            root.poster = seed.poster ?? enriched.poster
            root.imdbKey = imdb
            root.englishName = enriched.englishName
            root.year = enriched.year
            root.country = enriched.country
            if root.genres.isEmpty { root.genres = enriched.genres }
        }
        root.title = seed.showName + " \(selected) Sezonas"
        result.work = root
        result.seasons = order.map { n -> Work in
            if n == selected { return root }
            if var other = original.seasons?.first(where: { $0.seasonNumber == n && $0.cardID == seed.cardID }) {
                other.imdbKey = imdb
                other.poster = root.poster ?? other.poster
                return other
            }
            return Work(path:"/serialai/guide-\(imdb)-\(n)-sezonas",title:seed.showName+" \(n) Sezonas",poster:root.poster,
                        year:root.year,score:root.score,genres:root.genres,country:root.country,originalName:name ?? root.originalName,
                        englishName:root.englishName,russianName:root.russianName,age:root.age,release:root.release,
                        summary:result.synopsis,runtime:root.runtime,imdbKey:imdb,tmdbKey:root.tmdbKey,lithuanianName:root.lithuanianName)
        }
        return result
    }
}

actor TitleDirectory {
    static let shared = TitleDirectory()
    private var cache = [String:(Date, ScreenMetadata?)]()
    private var tasks = [String:Task<ScreenMetadata?,Never>]()
    func entry(_ work:Work) async -> ScreenMetadata? {
        guard !Task.isCancelled, !work.path.hasPrefix("local/"), !work.showName.isEmpty else { return nil }
        let key = (work.series ? "series|" : "movie|") + (ScreenMetadata.explicitID(work) ?? (MediaName.key(work.showName) + "|" + (work.displayYear ?? ""))) + "|" + (work.tmdbKey ?? "")
        if let cached = cache[key], cached.0 > Date() { return cached.1 }
        if let pending = tasks[key] { return await pending.value }
        let job = Task { await Self.retrieve(work) }
        tasks[key] = job
        let value = await job.value
        tasks[key] = nil
        if cache.count > 450 { cache = cache.filter { $0.value.0 > Date() }; if cache.count > 450 { cache.removeAll(keepingCapacity:true) } }
        let expiration = Date().addingTimeInterval(value == nil ? 50 : 10800)
        cache[key] = (expiration,value)

        return value
    }
    static func match(_ work:Work, in options:[Work]) -> Work? {
        let terms = Set(Visi.titles(work).map(MediaName.key))
        let exact = options.filter { candidate in
            candidate.series == work.series &&
                (work.displayYear == nil || candidate.displayYear == work.displayYear) &&
                !terms.isDisjoint(with:Visi.titles(candidate).map(MediaName.key))
        }
        return exact.count == 1 ? exact.first : nil
    }
    private static func retrieve(_ seed:Work) async -> ScreenMetadata? {
        var id = ScreenMetadata.explicitID(seed)
        var match:Work?
        if id == nil {
            let name = seed.englishName ?? seed.originalName ?? seed.showName
            let raw = SeasonTitle.parse(name).title
            let localized = await TitleLookup.shared.names(raw,year:seed.displayYear)
            if localized.matches(seed) { id = localized.artworkID }
            if id == nil {
                async let filmRows = FilmIndex.search(raw)
                async let catalogue = Cinemeta.searchTitles(raw,series:seed.series)
                let rows = await filmRows
                let additional = await catalogue
                match = Self.match(seed,in:rows) ?? Self.match(seed,in:additional)
                id = match?.imdbKey
            }
            if id == nil, seed.series, seed.displayYear != nil {
                // A provider can give the season's year instead of the premiere.
                let series = await TitleLookup.shared.names(raw)
                if series.series == true, series.keys.contains(MediaName.key(raw)) { id = series.artworkID }
            }
        }
        guard let id, id.take(#"^(tt\d{7,10})$"#) != nil else { return nil }
        let category = seed.series ? "series":"movie"
        let base = "https://v3-cinemeta.strem.io/meta/"+category+"/"+id+".json"
        async let published = People.request(FilmIndex.api+"titles/"+id,[:],timeout:5)
        let meta = await People.request(base,[:],timeout:5)?["meta"] as? ScreenMetadata.Row
        var detail = ScreenMetadata(imdb:id)
        if let meta {
            guard (meta["id"] as? String) == id, (meta["type"] as? String ?? category) == category else { return nil }
            if let number = FilmIndex.string(meta["moviedb_id"] ?? meta["tmdb_id"]), let expected = seed.tmdbKey,
               number != expected { return nil }
            detail.name = meta["name"] as? String
            detail.runtime = Record.minutes(from:FilmIndex.string(meta["runtime"]))
            detail.age = Publication.rating(FilmIndex.string(meta["certification"] ?? meta["contentRating"]))
            detail.score = FilmIndex.rating(meta["imdbRating"])
            detail.country = TileFacts.countryName(in:meta).map(TileFacts.short)
            detail.year = FilmIndex.string(meta["releaseInfo"] ?? meta["year"])?.take(#"^((?:19|20)\d{2})"#)
            if ScreenMetadata.explicitID(seed) == nil, let expected = seed.displayYear, let actual = detail.year,
               actual != expected, (!seed.series || (seed.seasonNumber ?? 1) == 1) { return nil }
            detail.release = (meta["released"] as? String)?.take(#"^(\d{4}-\d{2}-\d{2})"#)
            detail.poster = ScreenMetadata.safePoster(meta["poster"] as? String)
            detail.backdrop = ScreenMetadata.safePoster(meta["background"] as? String)
            detail.genre = (meta["genres"] as? [String])?.first.flatMap(Cinemeta.category)?.name
            detail.summary = meta["description"] as? String
            if seed.series {
                let rows = meta["videos"] as? [ScreenMetadata.Row] ?? []
                detail.schedule = AirDate.list(rows,imdb:id)
                detail.episodes = ScreenMetadata.numbers(rows)
            }
        }
        if seed.series && detail.episodes.isEmpty,
           let show = await People.request("https://api.tvmaze.com/lookup/shows",["imdb":id],timeout:3),
           (show["externals"] as? ScreenMetadata.Row)?["imdb"] as? String == id,
           let number = show["id"] as? Int,
           let page = await People.request("https://api.tvmaze.com/shows/"+String(number),["embed":"episodes"],timeout:4),
           page["id"] as? Int == number, let body = page["_embedded"] as? ScreenMetadata.Row {
            let rows = body["episodes"] as? [ScreenMetadata.Row] ?? []
            detail.episodes = ScreenMetadata.numbers(rows)
            detail.schedule = AirDate.list(rows,imdb:id)
            detail.name = detail.name ?? show["name"] as? String
            detail.summary = detail.summary ?? (show["summary"] as? String)?.plain
            detail.release = detail.release ?? show["premiered"] as? String
            detail.year = detail.year ?? detail.release?.take(#"^(\d{4})"#)
            detail.poster = detail.poster ?? ScreenMetadata.safePoster((show["image"] as? ScreenMetadata.Row)?["original"] as? String)
            detail.genre = detail.genre ?? (show["genres"] as? [String])?.first.flatMap(Cinemeta.category)?.name
            let network = (show["network"] ?? show["webChannel"]) as? ScreenMetadata.Row
            detail.country = detail.country ?? TileFacts.countryName(in:network ?? [:]).map(TileFacts.short)
        }
        if let row = await published, row["id"] as? String == id,
           let verified = FilmIndex.work(row), verified.series == seed.series {
            detail.poster = FilmIndex.photo(row) ?? detail.poster
            detail.runtime = detail.runtime ?? verified.runtime
            detail.score = verified.score ?? detail.score
            detail.name = detail.name ?? verified.showName
            detail.genre = detail.genre ?? (row["genres"] as? [String])?.first.flatMap(Cinemeta.category)?.name
            detail.summary = detail.summary ?? row["plot"] as? String
            detail.year = detail.year ?? verified.displayYear
        }
        detail.poster = detail.poster ?? match?.poster ?? URL(string:"https://images.metahub.space/poster/large/"+id+"/img")
        detail.name = detail.name ?? match?.showName
        detail.year = detail.year ?? match?.displayYear
        return detail
    }
}
