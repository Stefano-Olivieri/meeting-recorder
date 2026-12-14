import AppKit

enum Version {
    /// Numero letto dall'Info.plist, scritto da scripts/build-app.sh a partire dal file VERSION.
    static var current: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "sviluppo"
    }

    /// CHANGELOG.md incluso nell'app, con titoli in grassetto.
    static func changelog() -> NSAttributedString {
        let url = Bundle.main.url(forResource: "CHANGELOG", withExtension: "md")
        let source = url.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? "Changelog non disponibile."
        let out = NSMutableAttributedString()
        let body: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.labelColor]
        for line in source.components(separatedBy: "\n") {
            var text = line, attrs = body
            if line.hasPrefix("# ") {
                text = String(line.dropFirst(2))
                attrs[.font] = NSFont.boldSystemFont(ofSize: 20)
            } else if line.hasPrefix("## ") {
                text = String(line.dropFirst(3))
                attrs[.font] = NSFont.boldSystemFont(ofSize: 15)
            } else if line.hasPrefix("- ") {
                text = "•  " + line.dropFirst(2)
            }
            out.append(NSAttributedString(string: text.replacingOccurrences(of: "**", with: "") + "\n", attributes: attrs))
        }
        return out
    }
}
