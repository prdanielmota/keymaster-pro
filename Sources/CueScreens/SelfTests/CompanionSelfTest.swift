// Development self-tests: compiled into debug builds only, never into a release.
#if DEBUG
import Foundation
import Network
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

            // The audience page this Mac serves itself.
            do {
                let room = AudienceRoom.shared
                check("own page: off in a new library", !CompanionSettings().builtIn && !CompanionSettings().lan && CompanionSettings().port == 57180)
                if let old = try? JSONDecoder().decode(CompanionSettings.self, from: Data(#"{"enabled":true,"server":"x.example.org"}"#.utf8)) {
                    check("own page: an older library keeps its server", old.enabled && !old.builtIn && !old.lan && old.publicAddress.isEmpty)
                } else { check("own page: an older library keeps its server", false) }

                var own = CompanionSettings(); own.enabled = true; own.builtIn = true; own.port = 57931; own.title = "Sunday"
                store.editShow { $0.control.companion = own }
                companion.apply(); AudienceHost.shared.apply()
                check("own page: nothing to connect to", companion.status == "Served by this Mac" && !companion.connected)

                let t0 = Date(timeIntervalSince1970: 2_000_000)
                @MainActor func ask(_ method: String, _ path: String, _ body: [String: Any]? = nil, query: [String: String] = [:],
                         peer: String = "192.168.1.50", headers: [String: String] = [:], at: Date = t0) -> (status: Int, json: [String: Any], text: String) {
                    var req = HTTPRequest(method: method, path: path, query: query, headers: headers,
                                          body: body.flatMap { try? JSONSerialization.data(withJSONObject: $0) } ?? Data())
                    req.peer = peer
                    let resp = room.respond(req, at: at)
                    return (resp.status, (try? JSONSerialization.jsonObject(with: resp.body)) as? [String: Any] ?? [:], String(decoding: resp.body, as: UTF8.self))
                }
                let phoneA = "aaaaaaaa-0001", phoneB = "bbbbbbbb-0002"

                let page = ask("GET", "/")
                check("own page: the page is served", page.status == 200 && page.text.lowercased().hasPrefix("<!doctype html>"))
                check("own page: the page loads nothing from outside", !page.text.contains("http://") && !page.text.contains("https://") && !page.text.contains("innerHTML"))
                let st = ask("GET", "/state", query: ["d": phoneA])
                check("own page: state with no poll", st.status == 200 && st.json["title"] as? String == "Sunday" && st.json["poll"] is NSNull && st.json["hearts"] as? Bool == true)
                check("own page: no control behind it", ask("GET", "/api/status").status == 404 && ask("POST", "/api/command", ["c": "next"]).status == 404
                      && ask("GET", "/api/presentations").status == 404 && ask("GET", "/remote").status == 404)

                // Likes.
                var before = companion.likes
                check("own page: a like is a heart", ask("POST", "/like", ["d": phoneA]).status == 200 && companion.likes == before + 1)
                check("own page: a like needs a device", ask("POST", "/like", [:]).status == 400 && ask("POST", "/like", ["d": "x"]).status == 400
                      && ask("POST", "/like", ["d": "<script>alert(1)</script>"]).status == 400)
                before = companion.likes
                let burst = (0..<40).map { _ in ask("POST", "/like", ["d": phoneB]).status }
                check("own page: one phone is held to a pace", burst.contains(429) && companion.likes - before <= 8 && companion.likes > before)
                check("own page: the pace recovers", ask("POST", "/like", ["d": phoneB], at: t0.addingTimeInterval(5)).status == 200)
                before = companion.likes
                let crowd = (0..<120).map { i in ask("POST", "/like", ["d": "crowd-phone-\(i)"], at: t0.addingTimeInterval(7)).status }
                check("own page: a whole room tapping is thinned", crowd.allSatisfy { $0 == 200 } && companion.likes - before <= 30 && companion.likes - before >= 20)
                store.editShow { $0.control.companion.hearts = false }
                check("own page: hearts off refuses a like", ask("POST", "/like", ["d": phoneA], at: t0.addingTimeInterval(9)).status == 403)
                store.editShow { $0.control.companion.hearts = true }

                // A poll.
                check("own page: a poll needs two options", !room.openPoll(question: "Which?", options: ["Only one", " "]) && room.poll == nil)
                check("own page: a poll opens", room.openPoll(question: "Which  day?", options: ["Saturday", "", "Sunday"]) && room.poll?.options == ["Saturday", "Sunday"])
                check("own page: the screens get the poll", companion.poll?.question == "Which day?" && companion.poll?.options == ["Saturday", "Sunday"] && companion.poll?.total == 0)
                let pid = room.poll?.id ?? -1
                let open = ask("GET", "/state", query: ["d": phoneA]).json["poll"] as? [String: Any]
                check("own page: the phones get the poll", open?["question"] as? String == "Which day?" && (open?["mine"] as? NSNumber)?.intValue == -1)
                check("own page: a vote counts", ask("POST", "/vote", ["d": phoneA, "poll": pid, "option": 0]).status == 200 && room.poll?.counts == [1, 0] && companion.poll?.counts == [1, 0])
                check("own page: a second vote moves the first", ask("POST", "/vote", ["d": phoneA, "poll": pid, "option": 1]).status == 200 && room.poll?.counts == [0, 1])
                check("own page: another phone adds one", ask("POST", "/vote", ["d": phoneB, "poll": pid, "option": 1]).status == 200 && companion.poll?.counts == [0, 2])
                let mine = ask("GET", "/state", query: ["d": phoneA]).json["poll"] as? [String: Any]
                check("own page: a phone sees its own vote", (mine?["mine"] as? NSNumber)?.intValue == 1)
                check("own page: a vote for nothing is refused", ask("POST", "/vote", ["d": phoneA, "poll": pid + 7, "option": 0]).status == 404
                      && ask("POST", "/vote", ["d": phoneA, "poll": pid, "option": 9]).status == 404 && room.poll?.counts == [0, 2])
                var full = AudienceRoom.Poll(id: 1, question: "Q", options: ["A", "B"])
                for i in 0..<AudienceRoom.maxVoters { _ = full.vote("voter-\(i)", i % 2, from: "198.51.100.\(i % 10)") }
                check("own page: a poll counts no more than its top", !full.vote("one-more-voter", 0, from: "203.0.113.200") && full.vote("voter-0", 1)
                      && full.counts.reduce(0, +) == AudienceRoom.maxVoters && full.counts[1] == AudienceRoom.maxVoters / 2 + 1)
                var crowded = AudienceRoom.Poll(id: 2, question: "Q", options: ["A", "B"])
                for i in 0..<AudienceRoom.maxVotersPerAddress { _ = crowded.vote("same-\(i)", 0, from: "203.0.113.1") }
                check("own page: one address cannot take the whole poll", !crowded.vote("same-more", 0, from: "203.0.113.1")
                      && crowded.vote("same-3", 1, from: "203.0.113.1") && crowded.vote("someone-else", 1, from: "203.0.113.2"))
                let room400 = (0..<400).map { i in ask("POST", "/vote", ["d": "room-phone-\(i)", "poll": pid, "option": i % 2], peer: "203.0.113.50", at: t0.addingTimeInterval(12)).status }
                let again400 = (0..<400).map { i in ask("POST", "/vote", ["d": "room-phone-\(i)", "poll": pid, "option": 0], peer: "203.0.113.50", at: t0.addingTimeInterval(14)).status }
                check("own page: a whole room behind one address votes and changes its mind", room400.allSatisfy { $0 == 200 } && again400.allSatisfy { $0 == 200 }
                      && room.poll?.counts == [400, 2])
                room.closePoll()
                check("own page: closing takes it off the screens", room.poll == nil && companion.poll == nil
                      && ask("GET", "/state", query: ["d": phoneA]).json["poll"] is NSNull
                      && ask("POST", "/vote", ["d": phoneA, "poll": pid, "option": 0], at: t0.addingTimeInterval(20)).status == 404)

                // Questions.
                let shownBefore = companion.comment
                let long = String(repeating: "word ", count: 200)
                check("own page: a question waits", ask("POST", "/question", ["d": phoneA, "name": " Ana\n Maria ", "message": "First\nline\u{07}  and second"]).status == 200
                      && room.questions.count == 1 && room.questions.first?.message == "First line and second" && room.questions.first?.name == "Ana Maria"
                      && companion.comment == shownBefore)
                check("own page: a long question is cut", ask("POST", "/question", ["d": phoneA, "message": long]).status == 200 && (room.questions.last?.message.count ?? 999) <= AudienceRoom.maxQuestion)
                check("own page: questions are paced", ask("POST", "/question", ["d": phoneA, "message": "A third"]).status == 429 && room.questions.count == 2)
                check("own page: an empty question is refused", ask("POST", "/question", ["d": phoneB, "message": "  \n "]).status == 400)
                if let q = room.questions.first {
                    room.show(q.id)
                    check("own page: the operator shows a question", companion.comment?.message == "First line and second" && companion.comment?.name == "Ana Maria" && room.questions.first?.shown == true)
                    room.dismiss(q.id)
                    check("own page: a question is dismissed", room.questions.count == 1)
                } else { check("own page: the operator shows a question", false) }

                // Who is asking, and who may connect.
                var viaTunnel = HTTPRequest(method: "POST", path: "/like", query: [:], headers: ["cf-connecting-ip": "203.0.113.9"], body: Data())
                viaTunnel.peer = "127.0.0.1"
                var forged = viaTunnel; forged.peer = "192.168.1.77"
                check("own page: a tunnel names the phone", AudienceRoom.address(viaTunnel, behindTunnel: true) == "203.0.113.9"
                      && AudienceRoom.address(forged, behindTunnel: true) == "192.168.1.77")
                check("own page: with no tunnel the header is ignored", AudienceRoom.address(viaTunnel, behindTunnel: false) == "127.0.0.1")
                var lim = Limiter()
                let t1 = Date(timeIntervalSince1970: 3_000_000)
                for i in 0..<Limiter.maxBuckets { _ = lim.allow("k\(i)", perSecond: 1, burst: 1, now: t1) }
                let overTheTop = lim.allow("one more", perSecond: 1, burst: 1, now: t1.addingTimeInterval(2))
                check("own page: the limiter remembers no more than its top", overTheTop && lim.count == Limiter.maxBuckets)
                check("own page: a full limiter still paces who it knows", !lim.allow("k7", perSecond: 0.01, burst: 1, now: t1.addingTimeInterval(2)))
                check("own page: a full limiter clears out", lim.allow("later", perSecond: 1, burst: 1, now: t1.addingTimeInterval(40)) && lim.count < 10)
                let flood = (0..<2500).map { i in ask("GET", "/state", query: ["d": "flood-phone-\(i)"], peer: "198.51.100.7", at: t0.addingTimeInterval(30)).status }
                check("own page: one address asking too fast is refused", flood.prefix(1100).allSatisfy { $0 == 200 } && flood.contains(429))
                let listener = AudienceServer()
                let phone = NWEndpoint.hostPort(host: "192.168.1.50", port: 50000), here = NWEndpoint.hostPort(host: "127.0.0.1", port: 50000)
                AudienceServer.allowLAN(false)
                check("own page: closed to the network unless opened", listener.allows(here) && !listener.allows(phone))
                AudienceServer.allowLAN(true)
                check("own page: open to the network when asked", listener.allows(phone))
                AudienceServer.allowLAN(false)

                var l = own
                check("own page: no address for the room by default", AudienceHost.link(l, localAddress: "192.168.1.20") == nil)
                l.lan = true
                check("own page: this Mac's address on the network", AudienceHost.link(l, localAddress: "192.168.1.20") == "http://192.168.1.20:57931/")
                l.publicAddress = "companion.example.org"
                check("own page: the public address wins", AudienceHost.link(l, localAddress: "192.168.1.20") == "https://companion.example.org")
                check("own page: a code for the room", AudiencePanel.qr("https://companion.example.org") != nil)

                // The real listener, from this Mac.
                for _ in 0..<60 where !room.status.hasPrefix("Listening") { try? await Task.sleep(nanoseconds: 100_000_000) }
                check("own page: listening", room.status.hasPrefix("Listening"))
                r["own page status"] = room.status
                var got = false
                if let (d, resp) = try? await URLSession.shared.data(from: URL(string: "http://127.0.0.1:57931/state?d=\(phoneA)")!),
                   (resp as? HTTPURLResponse)?.statusCode == 200,
                   let j = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] { got = j["title"] as? String == "Sunday" }
                check("own page: answers a real request", got)
                // Four hundred phones ask for the state every two seconds: 200 requests a second, each on a new connection.
                let started = Date()
                let answered = await withTaskGroup(of: Bool.self) { group -> Int in
                    for i in 0..<2000 {
                        group.addTask {
                            var q = URLRequest(url: URL(string: "http://127.0.0.1:57931/state?d=load-phone-\(i % 400)")!)
                            q.timeoutInterval = 20
                            return ((try? await URLSession.shared.data(for: q))?.1 as? HTTPURLResponse)?.statusCode == 200
                        }
                    }
                    var n = 0
                    for await ok in group where ok { n += 1 }
                    return n
                }
                let took = Date().timeIntervalSince(started)
                r["own page load"] = "\(answered) of 2000 answered in \(String(format: "%.2f", took)) s (\(Int(2000 / max(took, 0.001))) a second), \(room.phones) phones counted"
                check("own page: keeps up with a full room", answered == 2000 && 2000 / max(took, 0.001) > 400)
                var post = URLRequest(url: URL(string: "http://127.0.0.1:57931/like")!)
                post.httpMethod = "POST"
                post.httpBody = try? JSONSerialization.data(withJSONObject: ["d": "cccccccc-0003"])
                before = companion.likes
                let liked = ((try? await URLSession.shared.data(for: post))?.1 as? HTTPURLResponse)?.statusCode == 200
                check("own page: a real like is a heart", liked && companion.likes == before + 1)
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
