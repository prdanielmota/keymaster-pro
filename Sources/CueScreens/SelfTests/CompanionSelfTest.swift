// Development self-tests: compiled into debug builds only, never into a release.
#if DEBUG
import Foundation
import AppKit
import SwiftUI

/// Development check for the audience companion: CUESCREENS_COMPANIONTEST=<report.json> on a throwaway library.
/// Feeds the service the server's messages, checks what each screen would draw and draws it the way the video
/// outputs do. With CUESCREENS_COMPANION_WS=<address> (and CUESCREENS_KEYMASTER_TOKEN, CUESCREENS_COMPANION_ROOM)
/// it also joins that server and waits for a like, a poll and an approved question sent by someone else.
@MainActor
enum CompanionSelfTest {
    /// Draws canvas sized `content` into a bitmap of its own, as the video outputs do (blue, green, red, alpha).
    private static func draw(_ content: AnyView, scale: CGFloat) -> CGImage? {
        let w = Int((canvasSize.width * scale).rounded()), h = Int((canvasSize.height * scale).rounded())
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        ctx.clear(CGRect(x: 0, y: 0, width: w, height: h))
        let renderer = ImageRenderer(content: content.frame(width: canvasSize.width, height: canvasSize.height))
        renderer.proposedSize = ProposedViewSize(canvasSize)
        renderer.render { _, paint in
            ctx.scaleBy(x: scale, y: scale)
            paint(ctx)
        }
        return ctx.makeImage()
    }

    static func runIfAsked() {
        let env = ProcessInfo.processInfo.environment
        guard let out = env["CUESCREENS_COMPANIONTEST"] else { return }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            var r: [String: Any] = [:]
            func check(_ name: String, _ ok: Bool) { r[name] = ok }
            let store = Store.shared, companion = KeyMasterCompanion.shared

            // Settings: off in a new library, read back, and a library saved before it existed.
            check("off in a new library", !ControlSettings().companion.enabled && !store.show.control.companion.enabled)
            var s = CompanionSettings(); s.enabled = true; s.server = "keymaster.example.org"; s.room = "sunday"
            var control = ControlSettings(); control.companion = s
            if let d = try? JSONEncoder().encode(control), let back = try? JSONDecoder().decode(ControlSettings.self, from: d) {
                check("saves and reads back", back.companion == s)
            } else { check("saves and reads back", false) }
            if let old = try? JSONDecoder().decode(ControlSettings.self, from: Data(#"{"midiEnabled":true}"#.utf8)) {
                check("an older library has it off", !old.companion.enabled && old.companion.room == "default")
            } else { check("an older library has it off", false) }
            check("no secret in the settings", !String(decoding: (try? JSONEncoder().encode(s)) ?? Data(), as: UTF8.self).lowercased().contains("token"))
            check("the connector can't switch it on", ObjectTools.operatorOnlyControlKeys.contains("companion"))

            // The socket address.
            func socket(_ server: String) -> String? { var c = CompanionSettings(); c.server = server; return c.socketURL?.absoluteString }
            check("https becomes its socket", socket("https://keymaster.example.org") == "wss://keymaster.example.org/ws")
            check("a bare host is https", socket("keymaster.example.org/") == "wss://keymaster.example.org/ws")
            check("http is a plain socket", socket("http://127.0.0.1:8080") == "ws://127.0.0.1:8080/ws")
            // The token goes only to the server it was saved for, and never unencrypted off this Mac.
            let secure = URL(string: "wss://keymaster.example.org/ws")!, plain = URL(string: "ws://keymaster.example.org/ws")!
            let local = URL(string: "ws://127.0.0.1:8080/ws")!
            check("token goes to its own server", KeyMasterCompanion.refusal(for: secure, savedHost: "keymaster.example.org", fromEnvironment: false) == nil)
            check("token refused to another server", KeyMasterCompanion.refusal(for: secure, savedHost: "other.example.org", fromEnvironment: false) != nil)
            check("token refused with no saved server", KeyMasterCompanion.refusal(for: secure, savedHost: nil, fromEnvironment: false) != nil)
            check("token refused unencrypted", KeyMasterCompanion.refusal(for: plain, savedHost: "keymaster.example.org", fromEnvironment: false) != nil)
            check("unencrypted allowed on this Mac", KeyMasterCompanion.refusal(for: local, savedHost: "127.0.0.1", fromEnvironment: false) == nil)
            check("a test run's token skips the saved server", KeyMasterCompanion.refusal(for: local, savedHost: nil, fromEnvironment: true) == nil)
            check("a socket address is kept", socket("wss://keymaster.example.org/ws") == "wss://keymaster.example.org/ws")
            check("no address, no socket", socket("  ") == nil && socket("ftp://x") == nil)
            check("blank room is the default room", { var c = CompanionSettings(); c.room = " "; return c.roomID == "default" }())

            // A screen to draw on: the library's first audience screen, with a stage screen beside it.
            if !store.show.screens.contains(where: { $0.role == .audience }) {
                store.editShow { $0.screens.append(ScreenConfig(name: "Main")) }
            }
            if !store.show.screens.contains(where: { $0.role == .stage }) {
                store.editShow { $0.screens.append(ScreenConfig(name: "Stage", role: .stage)) }
            }
            let main = store.show.screens.first { $0.role == .audience }!.id
            let stage = store.show.screens.first { $0.role == .stage }!.id
            let t0 = Date()

            // With the companion off: nothing from a server shows, the test hearts do.
            check("nothing up, nothing drawn", CompanionSnapshot.take(screenID: main) == nil && OverlaySnapshot.take(screenID: main).companion == nil)
            companion.handle(#"{"type":"audienceReaction","reaction":"like","clientId":"7","ts":1}"#, now: t0)
            check("a like is a heart", companion.hearts.count == 1 && companion.likes == 1)
            check("a heart shows on an audience screen", CompanionSnapshot.take(screenID: main, now: t0)?.hearts.count == 1)
            check("never on a stage screen", CompanionSnapshot.take(screenID: stage, now: t0) == nil)
            check("gone after its flight", CompanionSnapshot.take(screenID: main, now: t0.addingTimeInterval(KeyMasterCompanion.heartLife + 0.01)) == nil)
            let snap = OverlaySnapshot.take(screenID: main)
            check("the outputs draw it", snap.companion?.hearts.count == 1 && !snap.isEmpty)
            check("the outputs keep drawing while it rises", (snap.movingUntil ?? .distantPast) > Date())

            // The poll and the question, as the server sends them to its screens.
            let state = #"{"type":"stateUpdate","state":{"slideIndex":3,"mode":"slide","payload":[{"type":"bible","ref":"John 3:16"},{"type":"poll","question":"Which day suits you?","options":["Saturday","Sunday","Wednesday"]}],"pendingComments":[],"pollResults":{"3":{"0":{"0":2,"2":1}}},"pollVisible":true,"clients":4,"audienceCount":3}}"#
            companion.handle(state, now: t0)
            check("a poll off while the companion is off", companion.poll != nil && CompanionSnapshot.take(screenID: main, now: t0)?.poll == nil)
            store.editShow { $0.control.companion.enabled = true }     // no address: nothing is opened
            companion.apply()
            companion.handle(state, now: t0)
            let p = companion.poll
            check("the open poll", p?.question == "Which day suits you?" && p?.options == ["Saturday", "Sunday", "Wednesday"] && p?.slide == 3)
            check("its votes so far", p?.counts == [2, 0, 1] && p?.total == 3)
            companion.handle(#"{"type":"pollUpdate","slideIndex":3,"pollBlockIdx":0,"counts":[2,1,1]}"#, now: t0.addingTimeInterval(1))
            check("a vote updates it", companion.poll?.counts == [2, 1, 1] && companion.poll?.shownAt == t0)
            companion.handle(#"{"type":"pollUpdate","slideIndex":4,"pollBlockIdx":0,"counts":[9,9,9]}"#, now: t0)
            check("another slide's votes are left out", companion.poll?.counts == [2, 1, 1])
            check("the poll shows on the screen", CompanionSnapshot.take(screenID: main, now: t0)?.poll?.question == "Which day suits you?")
            store.editShow { $0.control.companion.poll = false }
            check("polls can be left out", CompanionSnapshot.take(screenID: main, now: t0)?.poll == nil)
            store.editShow { $0.control.companion.poll = true }
            store.editShow { $0.control.companion.screens = [stage] }
            check("a screen left out shows nothing", CompanionSnapshot.take(screenID: main, now: t0) == nil)
            store.editShow { $0.control.companion.screens = [] }
            companion.handle(#"{"type":"commentApproved","comment":{"id":12,"name":"Ana","message":"How do I join a small group?","ts":5}}"#, now: t0)
            check("an approved question", companion.comment?.name == "Ana" && companion.comment?.message == "How do I join a small group?")
            check("the question shows on the screen", CompanionSnapshot.take(screenID: main, now: t0)?.comment?.id == 12)
            companion.handle(#"{"type":"stateUpdate","state":{"slideIndex":3,"payload":[{"type":"poll","question":"Which day suits you?","options":["Saturday"]}],"pollVisible":false}}"#, now: t0)
            check("the operator hides the poll", companion.poll == nil)
            companion.handle(#"{"type":"stateUpdate","state":{"slideIndex":4,"payload":[],"pollVisible":true}}"#, now: t0)
            check("a slide with no poll", companion.poll == nil)
            companion.handle("not json", now: t0); companion.handle(#"{"type":"somethingNew"}"#, now: t0)
            check("unknown messages are ignored", companion.comment?.id == 12)

            // A heart's flight: rises, fades in and out, and is the same everywhere for the same like.
            let a = HeartFlight(seed: 42, t: 0.4), b = HeartFlight(seed: 42, t: 1.6)
            check("a heart rises", b.y < a.y && a.y < canvasSize.height && b.y > 0)
            check("a heart fades in and out", HeartFlight(seed: 42, t: 0).opacity == 0 && a.opacity == 1 && b.opacity < 1
                  && HeartFlight(seed: 42, t: KeyMasterCompanion.heartLife).opacity == 0)
            check("the same on every screen", HeartFlight(seed: 42, t: 0.4) == a && HeartFlight(seed: 43, t: 0.4) != a)
            check("stays on the canvas", (0..<200).allSatisfy { i in
                let f = HeartFlight(seed: UInt64(i) &* 7919, t: Double(i % 22) / 10)
                return f.x > 0 && f.x < canvasSize.width && f.y > 0 && f.y < canvasSize.height
            })

            // Drawn as the video outputs draw it: pink where the heart is, clear once it has gone.
            let heart = CompanionSnapshot(hearts: [KeyMasterCompanion.Heart(start: t0, seed: 42)])
            @MainActor func pink(_ snapshot: CompanionSnapshot, at t: Double) -> Int {
                let view = AnyView(CompanionOverlayView(snapshot: snapshot).environment(\.buildNow, t0.addingTimeInterval(t)))
                guard let cg = draw(view, scale: 0.25), let data = cg.dataProvider?.data, let p = CFDataGetBytePtr(data) else { return -1 }
                var n = 0
                for y in 0..<cg.height {
                    for x in 0..<cg.width {
                        let o = y * cg.bytesPerRow + x * 4      // blue, green, red, alpha
                        if p[o + 3] > 200, p[o + 2] > 200, p[o + 1] < 130, p[o] < 160 { n += 1 }
                    }
                }
                return n
            }
            let mid = pink(heart, at: 0.6), after = pink(heart, at: KeyMasterCompanion.heartLife + 0.05)
            r["heart pixels mid flight"] = mid
            check("a heart is drawn", mid > 40)
            check("and gone when it ends", after == 0)
            let cards = CompanionSnapshot(poll: KeyMasterCompanion.Poll(slide: 0, block: 0, question: "Which day suits you?", options: ["Saturday", "Sunday"], counts: [3, 1], shownAt: t0),
                                          comment: KeyMasterCompanion.Comment(id: 1, name: "Ana", message: "How do I join a small group?", shownAt: t0))
            let bar = pink(cards, at: 2)
            r["poll bar and name pixels"] = bar
            check("the poll's bars are drawn", bar > 200)
            if let cg = draw(AnyView(CompanionOverlayView(snapshot: CompanionSnapshot(hearts: heart.hearts, poll: cards.poll, comment: cards.comment))
                .environment(\.buildNow, t0.addingTimeInterval(0.6))), scale: 0.5) {
                let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])
                try? png?.write(to: URL(fileURLWithPath: out).deletingPathExtension().appendingPathExtension("png"))
            }

            // A real server, when one is given: join it and wait for what its audience sends.
            if let address = env["CUESCREENS_COMPANION_WS"] {
                let before = companion.likes
                store.editShow { $0.control.companion.server = address; $0.control.companion.room = env["CUESCREENS_COMPANION_ROOM"] ?? "default" }
                companion.apply()
                func wait(_ seconds: Double, _ done: () -> Bool) async -> Bool {
                    for _ in 0..<Int(seconds * 10) { if done() { return true }; try? await Task.sleep(nanoseconds: 100_000_000) }
                    return done()
                }
                check("server: signed in", await wait(10) { companion.connected })
                r["server status"] = companion.status
                check("server: a like arrived", await wait(20) { companion.likes > before })
                check("server: the poll arrived", await wait(10) { companion.poll != nil })
                check("server: a vote arrived", await wait(10) { (companion.poll?.total ?? 0) > 0 })
                check("server: a question arrived", await wait(10) { companion.comment != nil && companion.comment?.id != 12 })
                r["server poll"] = companion.poll.map { "\($0.question) \($0.options) \($0.counts)" } ?? ""
                r["server question"] = companion.comment.map { "\($0.name): \($0.message)" } ?? ""
            }

            store.editShow { $0.control.companion = CompanionSettings() }
            companion.apply()
            check("off again", companion.status == "Off" && !companion.connected && companion.poll == nil)

            r["failed"] = r.filter { ($0.value as? Bool) == false }.map(\.key).sorted()
            if let data = try? JSONSerialization.data(withJSONObject: r, options: [.prettyPrinted, .sortedKeys]) {
                try? data.write(to: URL(fileURLWithPath: out))
            }
            NSApp.terminate(nil)
        }
    }
}
#endif
