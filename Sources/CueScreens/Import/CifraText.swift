import Foundation

/// A song sheet with the chords on their own line above the words they belong to, the way they are shared
/// in Brazil ("cifra"):
///
///     [Refrão]
///     G        D/F#     Em
///     Words of the first line
///
/// Each chord sits over the syllable it lands on, so its column in the chord line is its place in the words
/// below. This turns such a sheet into ChordPro ("[G]Words of the [D/F#]first [Em]line"), which the rest of
/// the app already reads, and into plain lyrics for `LyricParser`.
enum CifraText {
    enum Row {
        case heading(String)
        case key(String)
        case words(plain: String, marked: String)
        case blank
    }

    private static let chordPattern = try! NSRegularExpression(
        pattern: #"^[A-G][#b♯♭]?(?:maj|min|dim|aug|sus|add|m|M|º|°|\+|-|\d|[()]|/[A-G][#b♯♭]?|/\d|[#b♯♭])*$"#)

    /// "G", "D/F#", "C#m7(b5)", "G7M", "A4", "E7(9)", "Bº", "F#m7/9".
    static func isChord(_ token: String) -> Bool {
        let t = token as NSString
        return t.length > 0 && chordPattern.firstMatch(in: token, range: NSRange(location: 0, length: t.length)) != nil
    }

    /// A token of a chord line that is not a chord and takes none away: bar lines, "2x", "(x2)".
    private static func isFiller(_ token: String) -> Bool {
        if ["|", "||", "-", "%", "/", "(", ")"].contains(token) { return true }
        let t = token.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "()"))
        return !t.isEmpty && t.contains("x") && t.allSatisfy { $0.isNumber || $0 == "x" }
    }

    /// "(G" and "D)" from "(G D)" are G and D; the brackets of "E7(9)" stay.
    private static func bare(_ token: String) -> String {
        var t = token
        if t.hasPrefix("(") { t.removeFirst() }
        if t.filter({ $0 == ")" }).count > t.filter({ $0 == "(" }).count, t.hasSuffix(")") { t.removeLast() }
        return t
    }

    /// The chords of a line and the column each starts at, or nil when the line holds anything but chords.
    static func chords(in line: String) -> [(column: Int, chord: String)]? {
        var found: [(Int, String)] = []
        var column = 0
        var token = ""
        var start = 0
        func close() -> Bool {
            defer { token = "" }
            if token.isEmpty || isFiller(token) { return true }
            let b = bare(token)
            guard isChord(b) else { return false }
            found.append((start + (token.hasPrefix("(") && !b.hasPrefix("(") ? 1 : 0), b))
            return true
        }
        for ch in line {
            if ch == " " || ch == "\t" {
                if !close() { return nil }
                column += ch == "\t" ? 8 - column % 8 : 1
            } else {
                if token.isEmpty { start = column }
                token.append(ch)
                column += 1
            }
        }
        if !close() { return nil }
        return found.isEmpty ? nil : found
    }

    static func isChordLine(_ line: String) -> Bool { chords(in: line) != nil }

    /// A sheet in this form has chord lines right above lines of words, more than once.
    static func looksLike(_ text: String) -> Bool {
        if TextImport.looksLikeChordPro(text) { return false }
        let lines = split(text)
        var pairs = 0
        for i in lines.indices.dropLast() where isChordLine(lines[i]) && isWords(lines[i + 1]) { pairs += 1 }
        return pairs >= 2
    }

    private static func split(_ text: String) -> [String] {
        text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
    }

    /// Guitar tablature ("E|--3--2--|") and the notes about tuning and capo carry no words.
    private static func isNoise(_ line: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces)
        if t.contains("--") && t.contains("|") { return true }
        let low = t.lowercased()
        return ["capotraste", "capo ", "capo:", "afinação", "afinacao", "tuning"].contains { low.hasPrefix($0) }
    }

    /// "Tom: G" names the key.
    private static func key(_ line: String) -> String? {
        let t = line.trimmingCharacters(in: .whitespaces)
        let low = t.lowercased()
        for pre in ["tom:", "tom ", "key:"] where low.hasPrefix(pre) {
            let first = t.dropFirst(pre.count).split(separator: " ").first.map(String.init) ?? ""
            return isChord(first) ? first : nil
        }
        return nil
    }

    /// "[Refrão]", "[Intro] G D Em", "Refrão:", "Intro: G D" each start a section.
    private static func heading(_ line: String) -> String? {
        let t = line.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("["), let end = t.firstIndex(of: "]") {
            let name = t[t.index(after: t.startIndex)..<end].trimmingCharacters(in: .whitespaces)
            let rest = t[t.index(after: end)...].trimmingCharacters(in: .whitespaces)
            if name.isEmpty || isChord(name) { return nil }
            return rest.isEmpty || isChordLine(rest) ? name : nil
        }
        if let n = LyricParser.sectionName(t) { return n }
        if let colon = t.firstIndex(of: ":") {
            let rest = t[t.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if isChordLine(rest), let n = LyricParser.sectionName(String(t[..<colon])) { return n }
        }
        return nil
    }

    private static func isWords(_ line: String) -> Bool {
        !line.trimmingCharacters(in: .whitespaces).isEmpty && !isChordLine(line) && heading(line) == nil
            && !isNoise(line) && key(line) == nil
    }

    /// Puts each chord of the line above into the words at its column.
    static func merge(chords: [(column: Int, chord: String)], into words: String) -> String {
        var chars: [Character] = []
        for ch in words {
            if ch == "\t" { chars += Array(repeating: " ", count: 8 - chars.count % 8) } else { chars.append(ch) }
        }
        while chars.last == " " { chars.removeLast() }
        for c in chords.sorted(by: { $0.column > $1.column }) {
            if c.column > chars.count { chars += Array(repeating: " ", count: c.column - chars.count) }
            chars.insert(contentsOf: "[\(c.chord)]", at: c.column)
        }
        return String(chars).trimmingCharacters(in: .whitespaces)
    }

    static func rows(_ text: String) -> [Row] {
        let lines = split(text)
        var out: [Row] = []
        var i = 0
        while i < lines.count {
            let line = lines[i]
            defer { i += 1 }
            if line.trimmingCharacters(in: .whitespaces).isEmpty { out.append(.blank); continue }
            if let k = key(line) { out.append(.key(k)); continue }
            if isNoise(line) { continue }
            if let h = heading(line) { out.append(.heading(h)); continue }
            if let cs = chords(in: line) {
                // Chords with no words under them (an intro, a solo) have nothing to show on a slide.
                if i + 1 < lines.count, isWords(lines[i + 1]) {
                    let words = lines[i + 1]
                    out.append(.words(plain: words.trimmingCharacters(in: .whitespaces), marked: merge(chords: cs, into: words)))
                    i += 1
                }
                continue
            }
            let plain = line.trimmingCharacters(in: .whitespaces)
            out.append(.words(plain: plain, marked: plain))
        }
        return out
    }

    /// The words alone, as `LyricParser` reads them.
    static func lyrics(_ text: String) -> String {
        var out: [String] = []
        for row in rows(text) {
            switch row {
            case .heading(let h): out += ["", "[\(h)]"]
            case .words(let plain, _): out.append(plain)
            case .blank: out.append("")
            case .key: break
            }
        }
        return out.joined(separator: "\n")
    }

    /// The same sheet in ChordPro: chords in brackets inside the words, section names as comments.
    static func chordPro(_ text: String) -> String {
        var out: [String] = []
        for row in rows(text) {
            switch row {
            case .heading(let h): out += ["", "{c: \(h)}"]
            case .words(_, let marked): out.append(marked)
            case .blank: out.append("")
            case .key(let k): out.append("{key: \(k)}")
            }
        }
        return out.joined(separator: "\n")
    }

    /// A song from such a sheet: slides from the words, each keeping its chords for the stage.
    static func presentation(_ text: String, title: String, linesPerSlide: Int = 0) -> Presentation {
        var p = Presentation(name: title, kind: .song, groups: LyricParser.parse(lyrics(text), linesPerSlide: linesPerSlide))
        p.themeID = nil   // follows its type's theme
        return ChordChart.attach(ChordChart.parse(chordPro(text)), to: p).presentation
    }
}
