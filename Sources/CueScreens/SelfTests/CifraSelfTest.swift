// Development self-tests: compiled into debug builds only, never into a release.
#if DEBUG
import Foundation

/// CUESCREENS_CIFRATEST=1 (with CUESCREENS_TOOLTEST, on a throwaway library): a song sheet with the chords on
/// a line above the words, and section names in Portuguese. The words are made up for the test.
enum CifraSelfTest {
    static let sheet = """
    Tom: G
    Capotraste na 2ª casa

    [Intro] G  D/F#  Em  C

    E|--3--2--0--|

    [Primeira Parte]
    G        D/F#
    A janela aberta deixa entrar
          Em7        C9
    O vento que acorda a manhã

    [Refrão]
    C         G/B
    Canta a rua inteira
    Am7(b5)    D4  D
    Canta sem parar

    Ponte:
    F#m7     B7(9)
    Sobe a ladeira devagar

    [Refrão]
    C         G/B
    Canta a rua inteira
    Am7(b5)    D4  D
    Canta sem parar
    """

    static func run() -> [String: Any] {
        var r: [String: Any] = [:]

        r["chords_read"] = ["G", "D/F#", "C#m7(b5)", "G7M", "A4", "E7(9)", "Bº", "F#m7/9", "Bb", "C7+", "Dsus4"].allSatisfy(CifraText.isChord)
        r["words_are_not_chords"] = !["Deus", "Em7x", "Amor", "Canta", "a", "H"].contains(where: CifraText.isChord)
        r["chord_line"] = CifraText.isChordLine("G   D/F#  | Em  C  (2x)") && !CifraText.isChordLine("A janela aberta")
        r["columns"] = CifraText.chords(in: "G    D")?.map(\.column) == [0, 5]
        r["merge"] = CifraText.merge(chords: [(0, "G"), (9, "D")], into: "A janela aberta") == "[G]A janela [D]aberta"
        r["merge_past_the_end"] = CifraText.merge(chords: [(0, "G"), (12, "D")], into: "Canta") == "[G]Canta       [D]"

        r["detected"] = CifraText.looksLike(sheet)
        r["plain_lyrics_not_detected"] = !CifraText.looksLike("A janela aberta\nDeixa entrar\n\nO vento da manhã\nE a rua")
        r["chordpro_not_detected"] = !CifraText.looksLike("{title: X}\n[G]A janela [D]aberta\n[C]Deixa entrar")

        let pro = CifraText.chordPro(sheet)
        r["key_line"] = pro.contains("{key: G}")
        r["first_line"] = pro.contains("[G]A janela [D/F#]aberta deixa entrar")
        r["heading_as_comment"] = pro.contains("{c: Refrão}") && pro.contains("{c: Primeira Parte}") && pro.contains("{c: Ponte}")
        r["no_tab_or_capo"] = !pro.contains("--") && !pro.lowercased().contains("capotraste")

        let lyrics = CifraText.lyrics(sheet)
        r["lyrics_have_no_chords"] = !lyrics.contains("D/F#") && !lyrics.contains("Am7") && lyrics.contains("Canta sem parar")

        let p = CifraText.presentation(sheet, title: "Teste", linesPerSlide: 2)
        r["groups"] = p.groups.map(\.name) == ["Primeira Parte", "Refrão", "Ponte"]
        r["key"] = p.key == "G"
        let slides = p.groups.flatMap(\.slides)
        r["slides_keep_words"] = slides.first?.plainText == "A janela aberta deixa entrar\nO vento que acorda a manhã"
        r["every_slide_has_chords"] = !slides.isEmpty && slides.allSatisfy { ($0.chords ?? "").contains("[") }
        r["chorus_chords"] = p.groups.first { $0.name == "Refrão" }?.slides.first?.chords?.contains("[G/B]") == true

        // Portuguese section names, typed bare.
        let names = ["Refrão", "refrão 2x", "Pré-Refrão", "Estrofe 2", "Verso 1", "Ponte:", "Coro", "Final", "Refrão (2x)"]
        r["portuguese_sections"] = names.allSatisfy { LyricParser.sectionName($0) != nil }
        r["lyric_is_not_a_section"] = LyricParser.sectionName("Refrão do meu coração") == nil && LyricParser.sectionName("Final feliz") == nil
        let g = LyricParser.parse("Estrofe 1\nA janela aberta\n\nRefrão\nCanta a rua\n\nPonte\nSobe a ladeira")
        r["portuguese_groups"] = g.map(\.name) == ["Estrofe 1", "Refrão", "Ponte"]
        r["portuguese_colors"] = SlideGroup.defaultColor(for: "Refrão") == SlideGroup.defaultColor(for: "Chorus")
            && SlideGroup.defaultColor(for: "Estrofe 1") == SlideGroup.defaultColor(for: "Verse 1")
            && SlideGroup.defaultColor(for: "Ponte") == SlideGroup.defaultColor(for: "Bridge")

        // A chart file in this form lines up with a song already in the library.
        let song = Presentation(name: "Teste", kind: .song, groups: LyricParser.parse(lyrics))
        let att = ChordChart.attach(ChordChart.parse(sheet), to: song)
        r["chart_file_attaches"] = att.total > 0 && att.matched == att.total

        r["failed"] = r.filter { ($0.value as? Bool) == false }.map(\.key).sorted()
        return r
    }
}
#endif
