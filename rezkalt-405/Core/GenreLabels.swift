import Foundation

// Keep provider links intact. Resolve stored and freshly fetched names on display.
enum GenreLabels {
    private static let rows = [
        ["Fantastiniai","Fantasy","sci-fi-fantasy","fantazija","fantastika","фэнтези"],
        ["Moksliniai","Sci-Fi","science-fiction","scifi","mokslinė fantastika","фантастика"],
        ["Animaciniai","Animation","animacija","мультфильм"],["Dokumentiniai","Documentary","dokumentika"],
        ["Dramos","Drama","драма"],["Veiksmo","Action","боевик"],
        ["Komedijos","Comedy","komedija","комедия"],["Nuotykiai","Adventure","nuotykių","приключения"],
        ["Kriminaliniai","Crime","kriminalai","криминал"],["Trileriai","Thriller","trileris","триллер"],
        ["Šeimai","Family","šeimyniniai","семейный"],["Siaubo","Horror","ужасы"],
        ["Romantiniai","Romance","romantic","мелодрама"],["Vesternai","Western"],["Istoriniai","History","historical"],
        ["Biografiniai","Biography","biografija","biopic"],["Kariniai","War","war-politics"],
        ["Mistiniai","Mystery","мистика"],["Detektyvai","Detective","детектив"],
        ["Muzikiniai","Music","musical"],["Sportas","Sport","sports","sportiniai"],
        ["Trumpametražiai","Short","short-film"],["Vaikams","Kids","children"],
        ["Realybės šou","Reality","reality-tv"],["Pokalbių laidos","Talk show","talk"],
        ["Televizijos filmai","TV Movie"],["Trileriai","Thriller","suspense"],
        ["Nuotykių ir veiksmo","Action & Adventure","action-and-adventure"],
        ["Mokslinės fantastikos","Science fiction & fantasy","sci-fi-and-fantasy"],
        ["Muilo operos","Soap"],["Naujienos","News"],["Žaidimų laidos","Game Show"],
        ["Anime","Anime"],["Kita","Other"],["Politika","Politics"],["Paslaptys","Supernatural"]
    ]
    private static let lookup: [String:[String]] = {
        var map = [String:[String]]()
        for row in rows { for term in row { map[SeasonTitle.key(term)] = row } }
        return map
    }()
    static func key(_ name:String) -> String {
        let slug = SeasonTitle.key(name)
        return lookup[slug].map { SeasonTitle.key($0[0]) } ?? slug
    }
    static func label(_ name:String, english:Bool) -> String {
        lookup[SeasonTitle.key(name)]?[english ? 1 : 0] ?? name
    }
    private static let regions: [String:String] = {
        var result = [String:String]()
        for code in Locale.Region.isoRegions where code.identifier.count == 2 {
            for id in ["en","lt","ru"] {
                if let name = Locale(identifier:id).localizedString(forRegionCode:code.identifier) {
                    result[SeasonTitle.key(name)] = code.identifier
                }
            }
            result[code.identifier.lowercased()] = code.identifier
        }
        return result.merging(["jav":"US","usa":"US","jk":"GB","uk":"GB","great-britain":"GB","united-states-of-america":"US"]) { _,new in new }
    }()
    static func country(_ text:String, english:Bool) -> String {
        let name = TileFacts.short(text)
        guard let id = regions[SeasonTitle.key(name)] else { return name }
        if id == "US" { return english ? "USA" : "JAV" }
        if id == "GB" { return english ? "UK" : "JK" }
        return Locale(identifier:english ? "en" : "lt").localizedString(forRegionCode:id) ?? name
    }
}
