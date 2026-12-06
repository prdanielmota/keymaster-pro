import SwiftUI
import CoreImage.CIFilterBuiltins

/// The operator's side of the audience page this Mac serves: the address and its QR code for the room, the
/// poll to open, and the questions that came in, each waiting to be put on the screens or dismissed.
struct AudiencePanel: View {
    var store = Store.shared
    var room = AudienceRoom.shared
    var companion = KeyMasterCompanion.shared

    var body: some View {
        let c = store.show.control.companion
        Group {
            if c.enabled && c.builtIn {
                HStack(alignment: .top, spacing: 0) {
                    address(c).frame(width: 250)
                    Divider()
                    pollColumn.frame(minWidth: 280, maxWidth: .infinity)
                    Divider()
                    questionsColumn.frame(minWidth: 300, maxWidth: .infinity)
                }
            } else {
                VStack(spacing: 8) {
                    Text("The audience page is off").font(Signal.subheading).foregroundStyle(Signal.ink)
                    Text("Turn on the audience companion in Settings > Network and choose \"This Mac\" as its source.")
                        .font(Signal.bodySm).foregroundStyle(Signal.inkMuted).multilineTextAlignment(.center)
                }
                .padding(40).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Signal.surface)
    }

    // MARK: The address

    private func address(_ c: CompanionSettings) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Caps("For the room")
            if let link = AudienceHost.link(c) {
                if let qr = Self.qr(link) {
                    Image(nsImage: qr).interpolation(.none).resizable().frame(width: 210, height: 210)
                        .padding(8).background(RoundedRectangle(cornerRadius: Signal.rMD).fill(.white))
                }
                Text(link).font(Signal.mono(11)).foregroundStyle(Signal.ink).textSelection(.enabled).lineLimit(2)
                Button("Copy the address") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(link, forType: .string)
                }
                .controlSize(.small)
            } else {
                Text("Only this Mac can open the page (http://127.0.0.1:\(String(c.port))/). Give it a public address, or open it to phones on this network, in Settings > Network.")
                    .font(Signal.bodySm).foregroundStyle(Signal.inkMuted)
            }
            Spacer()
            Text(room.status).font(Signal.mono(10)).foregroundStyle(Signal.inkSubtle)
            Text("\(room.phones) phones on the page · \(companion.likes) likes").font(Signal.mono(10)).foregroundStyle(Signal.inkMuted)
            Button("Test hearts") { companion.testHearts() }.controlSize(.small)
        }
        .padding(16)
    }

    static func qr(_ text: String) -> NSImage? {
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(text.utf8)
        f.correctionLevel = "M"
        guard let out = f.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)),
              let cg = CIContext().createCGImage(out, from: out.extent) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }

    // MARK: The poll

    private var draftOptions: [String] {
        room.draftOptions.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    private var pollColumn: some View {
        VStack(alignment: .leading, spacing: 10) {
            Caps("Poll")
            if let p = room.poll {
                Text(p.question).font(Signal.subheading).foregroundStyle(Signal.ink)
                let counts = p.counts, total = max(1, counts.reduce(0, +))
                ForEach(Array(p.options.enumerated()), id: \.offset) { i, option in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(option).font(Signal.bodySm).foregroundStyle(Signal.ink)
                            Spacer()
                            Text("\(counts[i])").font(Signal.mono(12)).foregroundStyle(Signal.inkMuted)
                        }
                        GeometryReader { g in
                            ZStack(alignment: .leading) {
                                RoundedRectangle(cornerRadius: 2).fill(Signal.surfaceSunken)
                                RoundedRectangle(cornerRadius: 2).fill(Signal.accentStrong)
                                    .frame(width: g.size.width * CGFloat(counts[i]) / CGFloat(total))
                            }
                        }
                        .frame(height: 5)
                    }
                }
                Text("\(counts.reduce(0, +)) votes. It shows on the phones and on the screens until it is closed.")
                    .font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle)
                Button("Close the poll") { room.closePoll() }
            } else {
                TextField("Question", text: Binding(get: { room.draftQuestion }, set: { room.draftQuestion = $0 }))
                    .textFieldStyle(.roundedBorder)
                Text("Options, one on each line").font(Signal.sans(11)).foregroundStyle(Signal.inkMuted)
                TextEditor(text: Binding(get: { room.draftOptions }, set: { room.draftOptions = $0 }))
                    .font(Signal.bodySm).frame(minHeight: 120, maxHeight: 180)
                    .scrollContentBackground(.hidden).padding(6)
                    .background(RoundedRectangle(cornerRadius: Signal.rMD).fill(Signal.surfaceRaised))
                Button("Open the poll") { room.openPoll(question: room.draftQuestion, options: draftOptions) }
                    .disabled(room.draftQuestion.trimmingCharacters(in: .whitespaces).isEmpty || draftOptions.count < 2)
                if !store.show.control.companion.poll {
                    Text("Polls are switched off in Settings: it would not show.").font(Signal.sans(11)).foregroundStyle(Signal.warning)
                }
            }
            Spacer()
        }
        .padding(16)
    }

    // MARK: Questions

    private var questionsColumn: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Caps("Questions")
                Spacer()
                if !room.questions.isEmpty { Button("Clear all") { room.clearQuestions() }.controlSize(.small) }
            }
            if room.questions.isEmpty {
                Text("Questions sent from the phones wait here. None goes on a screen until you show it.")
                    .font(Signal.bodySm).foregroundStyle(Signal.inkMuted)
                Spacer()
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(room.questions.reversed()) { q in
                            VStack(alignment: .leading, spacing: 6) {
                                Text(q.message).font(Signal.body).foregroundStyle(Signal.ink).textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                                HStack(spacing: 8) {
                                    Text(q.name.isEmpty ? "No name" : q.name).font(Signal.sans(11)).foregroundStyle(Signal.inkMuted).lineLimit(1)
                                    if q.shown { Text("SHOWN").font(Signal.eyebrow).foregroundStyle(Signal.success) }
                                    Spacer()
                                    Button(q.shown ? "Show again" : "Show on screens") { room.show(q.id) }.controlSize(.small)
                                    Button("Dismiss") { room.dismiss(q.id) }.controlSize(.small)
                                }
                            }
                            .padding(10)
                            .background(RoundedRectangle(cornerRadius: Signal.rMD).fill(Signal.surfaceRaised))
                        }
                    }
                }
            }
        }
        .padding(16)
    }
}
