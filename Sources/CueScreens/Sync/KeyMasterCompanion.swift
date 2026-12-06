import Foundation
import Observation

// MARK: - Audience companion (keyMaster)
//
// keyMaster is a companion server: people in the room open a page on their phones, tap a heart, vote in a poll
// and send questions. This service joins a keyMaster room as one of its screens and keeps what the audience is
// doing, so the screens can draw it over the slides: hearts that rise when someone taps like, the poll that is
// open with its live count, and a question the operator approved.
//
// The messages are keyMaster's own WebSocket protocol, read only: nothing is sent but the sign in. The address,
// the room and which screens show it are in the library; the access token is in the login keychain. It is off
// in a new library and only the operator turns it on (`ObjectTools.operatorOnlyControlKeys`).
//
// The app and the screens engine each keep their own connection, so the screens go on showing hearts while the
// app restarts. The two only talk about what the server can't tell them: a new token, and the test hearts.

/// Where the companion server is and what it may draw. Saved in the library, inside the control settings.
struct CompanionSettings: Codable, Hashable {
    var enabled = false
    /// The server: `https://keymaster.example.org`, or its socket address (`wss://…/ws`).
    var server = ""
    /// The room to join: the keyMaster presentation's id.
    var room = "default"
    /// The audience screens that show it; empty is every audience screen.
    var screens: [UUID] = []
    var hearts = true
    var poll = true
    var comments = true
    /// True when this Mac serves the audience page itself (`AudienceHost`), with no keyMaster server.
    var builtIn = false
    /// The port the audience page is served on. Nothing but the audience page answers there.
    var port = 57180
    /// Phones on the same network may open the page straight from this Mac. Off, only this Mac reaches it
    /// (and a tunnel running on it).
    var lan = false
    /// The page's public address, when a tunnel points at the port: what the QR code shows.
    var publicAddress = ""
    /// The heading on the phones.
    var title = ""

    init() {}
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = CompanionSettings()
        enabled = (try? c.decode(Bool.self, forKey: .enabled)) ?? d.enabled
        server = (try? c.decode(String.self, forKey: .server)) ?? d.server
        room = (try? c.decode(String.self, forKey: .room)) ?? d.room
        screens = (try? c.decode([UUID].self, forKey: .screens)) ?? d.screens
        hearts = (try? c.decode(Bool.self, forKey: .hearts)) ?? d.hearts
        poll = (try? c.decode(Bool.self, forKey: .poll)) ?? d.poll
        comments = (try? c.decode(Bool.self, forKey: .comments)) ?? d.comments
        builtIn = (try? c.decode(Bool.self, forKey: .builtIn)) ?? d.builtIn
        port = (try? c.decode(Int.self, forKey: .port)) ?? d.port
        lan = (try? c.decode(Bool.self, forKey: .lan)) ?? d.lan
        publicAddress = (try? c.decode(String.self, forKey: .publicAddress)) ?? d.publicAddress
        title = (try? c.decode(String.self, forKey: .title)) ?? d.title
    }

    /// The room as the server takes it: blank is its default room.
    var roomID: String {
        let r = room.trimmingCharacters(in: .whitespacesAndNewlines)
        return r.isEmpty ? "default" : r
    }

    /// The socket to open: a web address becomes its `/ws` socket, a socket address is used as typed.
    var socketURL: URL? {
        var s = server.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        if !s.contains("://") { s = "https://" + s }
        guard var c = URLComponents(string: s), let host = c.host, !host.isEmpty else { return nil }
        switch c.scheme?.lowercased() {
        case "https", "wss": c.scheme = "wss"
        case "http", "ws": c.scheme = "ws"
        default: return nil
        }
        if c.path.isEmpty || c.path == "/" { c.path = "/ws" }
        c.query = nil; c.fragment = nil
        return c.url
    }

    /// This as the plain values the connector's settings are made of.
    var jsonObject: Any {
        (try? JSONSerialization.jsonObject(with: (try? JSONEncoder().encode(self)) ?? Data())) ?? [String: Any]()
    }
}

extension Keychain {
    /// The companion server's operator token, or a session cookie (`name=value`).
    static let keyMaster = "keymaster-companion-token"
    /// The server that token was saved for. The token goes to no other: a library from somewhere else can name
    /// any server, and must not get this Mac's token sent to it.
    static let keyMasterHost = "keymaster-companion-host"
}

@MainActor
@Observable
final class KeyMasterCompanion {
    static let shared = KeyMasterCompanion()

    /// One like, rising. Where it goes is worked out from `seed`, so every screen draws it in the same place.
    struct Heart: Equatable, Identifiable {
        var id = UUID()
        var start: Date
        var seed: UInt64
    }

    /// The poll that is open, with the votes so far.
    struct Poll: Equatable {
        var slide: Int
        var block: Int
        var question: String
        var options: [String]
        var counts: [Int]
        var shownAt: Date
        var total: Int { counts.reduce(0, +) }
        func count(_ i: Int) -> Int { counts.indices.contains(i) ? counts[i] : 0 }
    }

    /// A question from the audience that the operator approved.
    struct Comment: Equatable {
        var id: Int
        var name: String
        var message: String
        var shownAt: Date
    }

    /// Seconds a heart is on screen, and an approved question.
    nonisolated static let heartLife = 2.2
    nonisolated static let commentLife = 12.0
    /// Hearts in the air at once: a room tapping together doesn't bury the slide.
    nonisolated static let maxHearts = 24

    var status = "Off"
    var connected = false
    /// Likes since the app started.
    private(set) var likes = 0
    private(set) var hearts: [Heart] = []
    private(set) var poll: Poll?
    private(set) var comment: Comment?

    @ObservationIgnored private var started = false
    @ObservationIgnored private var runningWith: String?
    @ObservationIgnored private var task: URLSessionWebSocketTask?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var retryDelay = 1.0
    @ObservationIgnored private var retry: DispatchWorkItem?
    @ObservationIgnored private var sweep: DispatchWorkItem?
    @ObservationIgnored private var commentEnd: DispatchWorkItem?
    @ObservationIgnored private var tokenVersion = 0
    @ObservationIgnored private var rng = SystemRandomNumberGenerator()

    private var settings: CompanionSettings { Store.shared.show.control.companion }

    /// Reads what the screens draw, so a view or the output renderer is told when it changes.
    func touch() { _ = hearts; _ = poll; _ = comment }

    // MARK: Starting and stopping

    /// Follows the library's settings from now on: connects when they turn it on, moves when the address or the
    /// room changes, and stops when they turn it off. Called once by the app and once by the screens engine.
    func start() {
        guard !started else { return }
        started = true
        DistributedNotificationCenter.default().addObserver(forName: Self.noteName, object: nil, queue: .main) { n in
            let object = n.object as? String
            MainActor.assumeIsolated { KeyMasterCompanion.shared.heard(object) }
        }
        watchSettings()
    }

    private func watchSettings() {
        withObservationTracking { _ = Store.shared.show.control.companion } onChange: {
            DispatchQueue.main.async { MainActor.assumeIsolated { KeyMasterCompanion.shared.watchSettings() } }
        }
        apply()
    }

    /// Connects, reconnects or stops to match the settings. Safe to call on every edit.
    func apply() {
        let s = settings
        let sig = !s.enabled ? nil : s.builtIn ? "this Mac" : "\(s.server)|\(s.roomID)|\(tokenVersion)"
        guard sig != runningWith else { return }
        disconnect()
        runningWith = sig
        guard sig != nil else { status = "Off"; return }
        // This Mac's own audience server hands its messages over with `deliver`: there is nothing to connect to.
        if s.builtIn { status = "Served by this Mac"; return }
        retryDelay = 1
        connect()
    }

    private func disconnect() {
        generation += 1
        retry?.cancel(); retry = nil
        commentEnd?.cancel(); commentEnd = nil
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        connected = false
        if poll != nil { poll = nil }
        if comment != nil { comment = nil }
    }

    // MARK: The connection

    /// The token to sign in with. CUESCREENS_KEYMASTER_TOKEN gives a test run one without touching the keychain.
    private static var secret: String {
        (ProcessInfo.processInfo.environment["CUESCREENS_KEYMASTER_TOKEN"] ?? Keychain.get(Keychain.keyMaster) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// True for this Mac itself, where an unencrypted socket never leaves the machine.
    static func isLoopback(_ host: String) -> Bool { ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host.lowercased()) }

    /// Why the token must not be sent to `url`, or nil when it may: it would travel unencrypted, or the
    /// server is not the one it was saved for.
    static func refusal(for url: URL, savedHost: String?, fromEnvironment: Bool) -> String? {
        let host = (url.host ?? "").lowercased()
        if url.scheme?.lowercased() != "wss" && !isLoopback(host) { return "The server must be https: the token is not sent unencrypted" }
        if !fromEnvironment && (savedHost ?? "").lowercased() != host { return "The token was saved for another server: save it again for \(host)" }
        return nil
    }

    private func connect() {
        let s = settings
        guard let url = s.socketURL else { status = "Add the server's address"; return }
        let secret = Self.secret
        guard !secret.isEmpty else { status = "Add the access token"; return }
        if let no = Self.refusal(for: url, savedHost: Keychain.get(Keychain.keyMasterHost),
                                 fromEnvironment: ProcessInfo.processInfo.environment["CUESCREENS_KEYMASTER_TOKEN"] != nil) {
            status = no
            return
        }
        // A session cookie (name=value) rides on the request, as a browser sends it; anything else is an
        // operator token, sent in the sign in message.
        let isCookie = secret.contains("=")
        var req = URLRequest(url: url)
        req.timeoutInterval = 15
        if isCookie { req.setValue(secret, forHTTPHeaderField: "Cookie") }
        let t = URLSession.shared.webSocketTask(with: req)
        task = t
        generation += 1
        let gen = generation
        status = "Connecting to \(url.host ?? "the server")"
        t.resume()
        let auth: [String: Any] = ["type": "auth", "token": isCookie ? "" : secret, "presentationId": s.roomID, "clientType": "telao"]
        if let d = try? JSONSerialization.data(withJSONObject: auth), let text = String(data: d, encoding: .utf8) {
            t.send(.string(text)) { _ in }
        }
        receive(t, gen)
    }

    private func receive(_ t: URLSessionWebSocketTask, _ gen: Int) {
        t.receive { result in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let me = KeyMasterCompanion.shared
                    guard me.generation == gen else { return }
                    switch result {
                    case .success(let m):
                        if case .string(let text) = m { me.handle(text) }
                        else if case .data(let d) = m, let text = String(data: d, encoding: .utf8) { me.handle(text) }
                        me.receive(t, gen)
                    case .failure:
                        me.dropped()
                    }
                }
            }
        }
    }

    /// The connection ended: try again, waiting longer each time (1 s up to 30 s).
    private func dropped() {
        task = nil
        if connected { connected = false; Live.shared.log("Companion: lost the server, trying again") }
        if poll != nil { poll = nil }
        let wait = retryDelay
        retryDelay = min(retryDelay * 2, 30)
        if !status.hasPrefix("Not accepted") { status = "Trying again in \(Int(wait)) s" }
        let work = DispatchWorkItem { MainActor.assumeIsolated { KeyMasterCompanion.shared.connect() } }
        retry = work
        DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: work)
    }

    // MARK: The server's messages

    /// One message from the server, as keyMaster sends it to its screens.
    func handle(_ text: String, now: Date = Date()) {
        guard let d = text.data(using: .utf8), let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let type = o["type"] as? String else { return }
        switch type {
        case "authOk":
            retryDelay = 1
            connected = true
            status = "Connected to room \(settings.roomID)"
            Live.shared.log("Companion: connected to room \(settings.roomID)")
        case "authError":
            // The server closes the connection next; a token that was refused is not tried again in a hurry.
            connected = false
            retryDelay = 30
            status = "Not accepted: \(o["message"] as? String ?? "check the token")"
        case "audienceReaction":
            likes += 1
            addHeart(now)
        case "stateUpdate":
            if let s = o["state"] as? [String: Any] { readState(s, now: now) }
        case "pollUpdate":
            guard var p = poll, Self.int(o["slideIndex"]) == p.slide, Self.int(o["pollBlockIdx"]) == p.block else { return }
            p.counts = Self.counts(o["counts"])
            poll = p
        case "commentApproved":
            guard let c = o["comment"] as? [String: Any] else { return }
            let message = (c["message"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !message.isEmpty else { return }
            show(Comment(id: Self.int(c["id"]) ?? 0, name: c["name"] as? String ?? "", message: message, shownAt: now))
        default:
            break
        }
    }

    /// The room's state: the open poll is the first poll among the current slide's blocks, while the operator
    /// has polls showing.
    private func readState(_ s: [String: Any], now: Date) {
        let slide = Self.int(s["slideIndex"]) ?? 0
        let visible = s["pollVisible"] as? Bool ?? true
        let blocks = (s["payload"] as? [Any] ?? []).compactMap { $0 as? [String: Any] }.filter { $0["type"] as? String == "poll" }
        guard visible, let block = blocks.first else {
            if poll != nil { poll = nil }
            return
        }
        let question = block["question"] as? String ?? ""
        let options = (block["options"] as? [Any] ?? []).map { $0 as? String ?? "\($0)" }
        var counts: [Int] = []
        if let results = s["pollResults"] as? [String: Any], let ofSlide = results[String(slide)] as? [String: Any] {
            counts = Self.counts(ofSlide["0"])
        }
        // The same poll keeps the moment it came up, so a vote doesn't fade it in again.
        let since = poll.flatMap { $0.slide == slide && $0.question == question ? $0.shownAt : nil } ?? now
        let next = Poll(slide: slide, block: 0, question: question, options: options, counts: counts, shownAt: since)
        if next != poll { poll = next }
    }

    private static func int(_ v: Any?) -> Int? { (v as? NSNumber)?.intValue }

    /// Votes per option: the server sends a list, or a table of option number to votes.
    static func counts(_ raw: Any?) -> [Int] {
        if let a = raw as? [NSNumber] { return a.map(\.intValue) }
        guard let t = raw as? [String: Any], let top = t.keys.compactMap({ Int($0) }).max(), top >= 0, top < 1000 else { return [] }
        var out = [Int](repeating: 0, count: top + 1)
        for (k, v) in t { if let i = Int(k), out.indices.contains(i), let n = (v as? NSNumber)?.intValue { out[i] = n } }
        return out
    }

    // MARK: Hearts and questions

    private func addHeart(_ now: Date) {
        hearts.removeAll { now.timeIntervalSince($0.start) >= Self.heartLife }
        guard hearts.count < Self.maxHearts else { return }
        hearts.append(Heart(start: now, seed: rng.next()))
        sweepLater()
    }

    /// Clears the hearts that have gone once the last one is done, so the screens draw one clean frame after.
    private func sweepLater() {
        sweep?.cancel()
        guard let last = hearts.map(\.start).max() else { return }
        let work = DispatchWorkItem {
            MainActor.assumeIsolated {
                let me = KeyMasterCompanion.shared
                let now = Date()
                me.hearts.removeAll { now.timeIntervalSince($0.start) >= Self.heartLife }
                if !me.hearts.isEmpty { me.sweepLater() }
            }
        }
        sweep = work
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0.05, last.addingTimeInterval(Self.heartLife + 0.15).timeIntervalSinceNow), execute: work)
    }

    private func show(_ c: Comment) {
        comment = c
        commentEnd?.cancel()
        let work = DispatchWorkItem {
            MainActor.assumeIsolated {
                let me = KeyMasterCompanion.shared
                if me.comment?.id == c.id, me.comment?.shownAt == c.shownAt { me.comment = nil }
            }
        }
        commentEnd = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.commentLife, execute: work)
    }

    // MARK: Between the app and the screens engine

    private static let noteName = Notification.Name("org.osmota.keymasterpro.companion")

    private enum Note: String { case hearts, token, message }

    /// A message from this Mac's own audience server, in the same form a keyMaster server sends: drawn here
    /// and passed to the screens engine, which has no server of its own.
    func deliver(_ message: [String: Any]) {
        guard let d = try? JSONSerialization.data(withJSONObject: message), let text = String(data: d, encoding: .utf8) else { return }
        handle(text)
        tell(.message, text)
    }

    /// Tells the other process on this library (the app tells the engine, and the other way).
    private func tell(_ n: Note, _ payload: String = "") {
        let object = "\(Store.shared.root.path)\n\(getpid())\n\(n.rawValue)" + (payload.isEmpty ? "" : "\n" + payload)
        DistributedNotificationCenter.default().postNotificationName(Self.noteName, object: object, userInfo: nil, deliverImmediately: true)
    }

    private func heard(_ object: String?) {
        let parts = (object ?? "").components(separatedBy: "\n")
        guard parts.count >= 3, parts[0] == Store.shared.root.path, parts[1] != String(getpid()), let n = Note(rawValue: parts[2]) else { return }
        switch n {
        case .message:
            // Only while this library is set to serve the audience itself.
            if settings.enabled && settings.builtIn { handle(parts.dropFirst(3).joined(separator: "\n")) }
        case .hearts: burst()
        case .token: tokenVersion += 1; apply()
        }
    }

    /// The Test button: a few hearts on every screen that shows the companion, with no server.
    func testHearts() {
        burst()
        tell(.hearts)
    }

    private func burst() {
        for i in 0..<6 {
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(i) * 0.22) {
                MainActor.assumeIsolated { KeyMasterCompanion.shared.addHeart(Date()) }
            }
        }
    }

    /// The token was saved or removed in Settings: sign in again here and in the screens engine.
    func tokenChanged() {
        tokenVersion += 1
        apply()
        tell(.token)
    }
}
