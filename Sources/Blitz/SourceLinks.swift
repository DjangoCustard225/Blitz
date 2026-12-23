import Foundation

/// Finds source addresses in whatever the user pasted or imported.
enum SourceLinks {
    /// The web addresses in `text`, in order and without repeats. It can be one address, a list
    /// of them, links that open AltStore, SideStore or Feather, or JSON.
    static func find(in text: String) -> [String] {
        var words: [String]
        if let json = try? JSONSerialization.jsonObject(with: Data(text.utf8)) {
            words = addresses(in: json)
        } else {
            words = text.split(whereSeparator: \.isWhitespace)
                .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\"'<>(),;")) }
            // Typed by hand, the scheme is often left out.
            if words.count == 1, !words[0].contains("://"), words[0].contains(".") { words[0] = "https://" + words[0] }
        }
        var seen = Set<String>()
        return words.compactMap(webAddress).filter { seen.insert($0).inserted }
    }

    /// A list of addresses, or of objects that hold one, at the top or under "sources". A source's
    /// own file gives its address alone, not every download link in it.
    private static func addresses(in json: Any) -> [String] {
        if let list = json as? [Any] {
            return list.compactMap { $0 as? String ?? ($0 as? [String: Any]).flatMap(address) }
        }
        guard let object = json as? [String: Any] else { return [] }
        if let list = object["sources"] as? [Any] { return addresses(in: list) }
        return address(in: object).map { [$0] } ?? []
    }

    private static func address(in object: [String: Any]) -> String? {
        object["sourceURL"] as? String ?? object["url"] as? String
    }

    private static func webAddress(_ text: String) -> String? {
        guard let parts = URLComponents(string: text), let scheme = parts.scheme?.lowercased() else { return nil }
        if ["http", "https"].contains(scheme) { return parts.host?.isEmpty == false ? text : nil }
        // altstore://source?url=https://… and feather://source/https://…
        let inner = parts.queryItems?.first { $0.name == "url" }?.value
            ?? text.range(of: "://source/").map { String(text[$0.upperBound...]) }
        guard let inner, let inside = URLComponents(string: inner)?.scheme?.lowercased(),
              ["http", "https"].contains(inside) else { return nil }
        return webAddress(inner)
    }
}
