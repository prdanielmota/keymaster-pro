import Foundation
import Network
import Observation

// MARK: - The audience page, served by this Mac
//
// People in the room open a page on their phones: a heart to tap, the poll that is open, and a box to send a
// question. This Mac serves that page itself on a port of its own, so a service needs no other server. What
// the audience does is handed to `KeyMasterCompanion` in the same messages a keyMaster server sends, and the
// screens draw it the same way.
//
// The page is public by purpose, and nothing else answers on its port: it gives out the open poll and its
// count, and takes a like, a vote or a question. The slides, the library and the control commands are not
// reachable from it. Every phone is held to a pace, and a question shows on a screen only after the operator
// picks it.

/// What the audience is doing, and what the operator has opened for it.
@MainActor
@Observable
final class AudienceRoom {
    static let shared = AudienceRoom()

    struct Poll: Equatable {
        var id: Int
        var question: String
        var options: [String]
        /// The option each phone chose. A phone that votes again moves its vote.
        private(set) var votes: [String: Int] = [:]
        /// Votes for each option, kept as the votes come in.
        private(set) var counts: [Int]

        init(id: Int, question: String, options: [String]) {
            self.id = id; self.question = question; self.options = options
            counts = [Int](repeating: 0, count: options.count)
        }

        /// New voters each address has brought, so one address cannot take every place in the poll.
        private var voters: [String: Int] = [:]

        /// Records a phone's vote. False when the poll, or the phone's address, has no room for one more voter.
        mutating func vote(_ device: String, _ option: Int, from address: String = "") -> Bool {
            guard counts.indices.contains(option) else { return false }
            if let old = votes[device] { counts[old] -= 1 }
            else {
                guard votes.count < AudienceRoom.maxVoters, voters[address, default: 0] < AudienceRoom.maxVotersPerAddress else { return false }
                voters[address, default: 0] += 1
            }
            votes[device] = option
            counts[option] += 1
            return true
        }
    }

    struct Question: Equatable, Identifiable {
        var id: Int
        var name: String
        var message: String
        var at: Date
        var shown = false
    }

    nonisolated static let maxQuestion = 280
    nonisolated static let maxName = 40
    nonisolated static let maxOptions = 8
    /// Questions kept waiting for the operator. More than this and new ones are turned away.
    nonisolated static let maxWaiting = 100
    /// Phones one poll counts. A room is a few hundred; this only stops made-up phones from filling memory.
    nonisolated static let maxVoters = 5_000
    /// And from one address: a whole room behind one router fits, with places left for everyone else.
    nonisolated static let maxVotersPerAddress = 1_500
    /// Hearts sent up the screens in a second, however many phones tap.
    nonisolated static let heartsPerSecond = 30.0

    var status = "Off"
    private(set) var poll: Poll?
    private(set) var questions: [Question] = []
    /// The poll being written, kept here so closing the window doesn't lose it.
    var draftQuestion = ""
    var draftOptions = ""

    @ObservationIgnored private var nextID = 1
    @ObservationIgnored private var seen: [String: Date] = [:]
    @ObservationIgnored private var limiter = Limiter()
    @ObservationIgnored private var beat: Timer?
    @ObservationIgnored private var counted = Date.distantPast
    nonisolated static let maxSeen = 20_000
    /// Phones that asked for the page's state in the last few seconds.
    private(set) var phones = 0

    private var settings: CompanionSettings { Store.shared.show.control.companion }

    // MARK: The operator

    /// Opens a poll for the phones and the screens. Blank options are dropped; it needs two.
    @discardableResult
    func openPoll(question: String, options: [String]) -> Bool {
        let q = Self.clean(question, max: 200)
        let opts = options.map { Self.clean($0, max: 80) }.filter { !$0.isEmpty }.prefix(Self.maxOptions)
        guard !q.isEmpty, opts.count >= 2 else { return false }
        poll = Poll(id: nextID, question: q, options: Array(opts))
        nextID += 1
        sendState()
        // The screens engine may start after the poll opened: it is told again every few seconds.
        beat?.invalidate()
        beat = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { _ in
            MainActor.assumeIsolated { AudienceRoom.shared.sendState() }
        }
        return true
    }

    func closePoll() {
        guard poll != nil else { return }
        poll = nil
        beat?.invalidate(); beat = nil
        sendState()
    }

    /// Puts a question on the screens. It stays in the list, marked as shown.
    func show(_ id: Int) {
        guard let i = questions.firstIndex(where: { $0.id == id }) else { return }
        questions[i].shown = true
        let q = questions[i]
        KeyMasterCompanion.shared.deliver(["type": "commentApproved", "comment": ["id": q.id, "name": q.name, "message": q.message]])
    }

    func dismiss(_ id: Int) { questions.removeAll { $0.id == id } }
    func clearQuestions() { questions = [] }

    /// Forgets the room: the server stopped.
    func reset() {
        closePoll()
        questions = []
        seen = [:]
        phones = 0
    }

    /// The room as a keyMaster server describes it to its screens.
    private func sendState() {
        var state: [String: Any] = ["slideIndex": 0, "pollVisible": poll != nil, "payload": [Any]()]
        if let p = poll {
            state["payload"] = [["type": "poll", "question": p.question, "options": p.options]]
            state["pollResults"] = ["0": ["0": p.counts]]
        }
        KeyMasterCompanion.shared.deliver(["type": "stateUpdate", "state": state])
    }

    // MARK: The phones

    /// Answers one request from a phone.
    func respond(_ req: HTTPRequest, at now: Date = Date()) -> HTTPResponse {
        var path = req.path
        while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
        let s = settings
        switch (req.method, path) {
        case ("GET", "/"), ("HEAD", "/"), ("GET", "/index.html"):
            return HTTPResponse(status: 200, contentType: "text/html; charset=utf-8", body: Data(AudiencePage.html.utf8))
        case ("GET", "/state"):
            // A whole room behind one address asks a few hundred times a second; far past that is not a room.
            guard limiter.allow("state@" + address(req), perSecond: 600, burst: 1200, now: now) else { return .error(429, "slow down") }
            let device = Self.device(req.query["d"])
            if let device { noteSeen(device, now) }
            var out: [String: Any] = ["title": s.title, "hearts": s.hearts, "questions": s.comments, "poll": NSNull()]
            if s.poll, let p = poll {
                out["poll"] = ["id": p.id, "question": p.question, "options": p.options, "counts": p.counts,
                               "mine": device.flatMap { p.votes[$0] } ?? -1] as [String: Any]
            }
            return .json(out)
        case ("POST", "/like"):
            guard s.hearts else { return .error(403, "off") }
            guard let device = Self.device(body(req)["d"] as? String) else { return .error(400, "no device") }
            guard limiter.allow("like@" + address(req), perSecond: 400, burst: 800, now: now),
                  limiter.allow("like:" + device, perSecond: 4, burst: 8, now: now) else { return .error(429, "slow down") }
            // A whole room tapping at once is hundreds of likes a second, and a screen holds a couple of dozen
            // hearts: past that pace a like is accepted and not drawn.
            if limiter.allow("hearts", perSecond: Self.heartsPerSecond, burst: Self.heartsPerSecond, now: now) {
                KeyMasterCompanion.shared.deliver(["type": "audienceReaction", "reaction": "like"])
            }
            return .json(["ok": true])
        case ("POST", "/vote"):
            let b = body(req)
            guard let device = Self.device(b["d"] as? String) else { return .error(400, "no device") }
            guard s.poll, var p = poll, (b["poll"] as? NSNumber)?.intValue == p.id,
                  let option = (b["option"] as? NSNumber)?.intValue, p.options.indices.contains(option) else { return .error(404, "no such poll") }
            guard limiter.allow("vote@" + address(req), perSecond: 200, burst: 2000, now: now),
                  limiter.allow("vote:" + device, perSecond: 1, burst: 5, now: now) else { return .error(429, "slow down") }
            guard p.vote(device, option, from: address(req)) else { return .error(429, "full") }
            poll = p
            KeyMasterCompanion.shared.deliver(["type": "pollUpdate", "slideIndex": 0, "pollBlockIdx": 0, "counts": p.counts])
            return .json(["ok": true, "counts": p.counts])
        case ("POST", "/question"):
            guard s.comments else { return .error(403, "off") }
            let b = body(req)
            guard let device = Self.device(b["d"] as? String) else { return .error(400, "no device") }
            let message = Self.clean(b["message"] as? String ?? "", max: Self.maxQuestion)
            guard !message.isEmpty else { return .error(400, "empty") }
            guard limiter.allow("ask@" + address(req), perSecond: 5, burst: 200, now: now),
                  limiter.allow("ask:" + device, perSecond: 0.05, burst: 2, now: now) else { return .error(429, "slow down") }
            guard questions.filter({ !$0.shown }).count < Self.maxWaiting else { return .error(429, "full") }
            questions.append(Question(id: nextID, name: Self.clean(b["name"] as? String ?? "", max: Self.maxName), message: message, at: now))
            nextID += 1
            return .json(["ok": true])
        default:
            return .error(404, "not found")
        }
    }

    private func body(_ req: HTTPRequest) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: req.body)) as? [String: Any] ?? [:]
    }

    /// Counts the phones on the page. The list is swept and counted once a second, not on every request,
    /// and holds no more than `maxSeen`: past that a new phone is served and not counted.
    private func noteSeen(_ device: String, _ now: Date) {
        if seen[device] != nil || seen.count < Self.maxSeen { seen[device] = now }
        guard abs(now.timeIntervalSince(counted)) >= 1 else { return }
        counted = now
        seen = seen.filter { now.timeIntervalSince($0.value) < 8 }
        if seen.count != phones { phones = seen.count }
    }

    /// Who sent the request, with the tunnel's word taken only when the operator gave the page a public address.
    private func address(_ req: HTTPRequest) -> String {
        Self.address(req, behindTunnel: !settings.publicAddress.trimmingCharacters(in: .whitespaces).isEmpty)
    }

    /// The id a phone made up for itself and keeps: letters, digits and dashes, 8 to 64 long.
    nonisolated static func device(_ raw: String?) -> String? {
        guard let raw, (8...64).contains(raw.count),
              raw.unicodeScalars.allSatisfy({ ($0.isASCII && CharacterSet.alphanumerics.contains($0)) || $0 == "-" }) else { return nil }
        return raw
    }

    /// Who sent the request. Behind a tunnel every request comes from this Mac, and the tunnel names the phone
    /// in a header. That header is believed only for a request from this Mac while a tunnel is in use: from
    /// anywhere else, or with no tunnel, whoever sends the request could write it.
    nonisolated static func address(_ req: HTTPRequest, behindTunnel: Bool) -> String {
        if behindTunnel, NetAccess.isLoopback(req.peer), let via = req.headers["cf-connecting-ip"], !via.isEmpty, via.count <= 64 { return via }
        return req.peer
    }

    /// One line of plain text: no line breaks or control characters, runs of spaces closed up, cut to `max`.
    nonisolated static func clean(_ raw: String, max: Int) -> String {
        let flat = String(String.UnicodeScalarView(raw.unicodeScalars.map { CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) ? " " : $0 }))
        let joined = flat.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
        return String(joined.prefix(max))
    }
}

/// So many a second, with a little saved up for a burst, for each name it is asked about.
struct Limiter {
    static let maxBuckets = 50_000
    private var buckets: [String: (tokens: Double, at: Date)] = [:]
    private var swept = Date.distantPast
    var count: Int { buckets.count }

    mutating func allow(_ key: String, perSecond: Double, burst: Double, now: Date) -> Bool {
        // A hard top on what is remembered: full, it is swept at most once a second, and a name it has no room
        // for is let through unremembered. Refusing it instead would let one sender of made-up names lock
        // everyone else out; the pace for all requests together still holds.
        if buckets[key] == nil && buckets.count >= Self.maxBuckets {
            if abs(now.timeIntervalSince(swept)) >= 1 {
                swept = now
                buckets = buckets.filter { now.timeIntervalSince($0.value.at) < 30 }
            }
            if buckets.count >= Self.maxBuckets { return true }
        }
        var b = buckets[key] ?? (burst, now)
        b.tokens = min(burst, b.tokens + max(0, now.timeIntervalSince(b.at)) * perSecond)
        b.at = now
        defer { buckets[key] = b }
        guard b.tokens >= 1 else { return false }
        b.tokens -= 1
        return true
    }
}

/// The listener for the audience page: one small request a connection.
final class AudienceServer: NetServer, @unchecked Sendable {
    /// A phone sends a few hundred bytes; anything bigger is not a phone.
    static let maxRequest = 16_384
    private static let lock = NSLock()
    nonisolated(unsafe) private static var lanAllowed = false

    nonisolated(unsafe) private static var tunnel = false

    static func allowLAN(_ on: Bool) { lock.lock(); lanAllowed = on; lock.unlock() }
    /// True while the page has a public address, which is when a tunnel's word on who is asking is taken.
    static func behindTunnel(_ on: Bool) { lock.lock(); tunnel = on; lock.unlock() }
    private static var isBehindTunnel: Bool { lock.lock(); defer { lock.unlock() }; return tunnel }

    init() {
        super.init(name: "Audience")
        maxConnections = 1024
    }

    /// This Mac always (the operator's own browser, and a tunnel running here); other computers only while
    /// the operator has the page open to the network. The control access settings play no part.
    override func allows(_ endpoint: NWEndpoint) -> Bool {
        guard case .hostPort(let host, _) = endpoint else { return false }
        let h = "\(host)"
        if NetAccess.isLoopback(h) || NetAccess.isThisMac(h) { return true }
        Self.lock.lock(); defer { Self.lock.unlock() }
        return Self.lanAllowed
    }

    /// Requests handed to the main thread and not answered yet. On queue.
    private var waiting = 0
    /// More than this waiting and the next is turned away here, before it costs the main thread anything.
    static let maxWaiting = 256
    private var gate = Limiter()
    private static let page = HTTPResponse(status: 200, contentType: "text/html; charset=utf-8", body: Data(AudiencePage.html.utf8))

    override func accepted(_ c: NWConnection) {
        receive(c, buffer: Data())
        // Held weakly: a connection that is done is not kept around for its deadline.
        queue.asyncAfter(deadline: .now() + 10) { [weak self, weak c] in if let c { self?.close(c) } }
    }

    private func receive(_ c: NWConnection, buffer: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            var buf = buffer
            if let data { buf.append(data) }
            if buf.count > AudienceServer.maxRequest { self.send(c, .error(413, "request too large")); return }
            switch HTTPServer.parse(buf) {
            case .complete(var req):
                // Everything is paced here first, whatever it asks for: a flood is refused on this queue and
                // never reaches the main thread, which is also drawing the screens.
                // Each address first, at well under the pace for everyone together, so one sender cannot use
                // up the whole room's share.
                req.peer = NetServer.peer(c)
                let now = Date()
                guard self.gate.allow(AudienceRoom.address(req, behindTunnel: AudienceServer.isBehindTunnel), perSecond: 700, burst: 1400, now: now),
                      self.gate.allow("everyone together", perSecond: 1500, burst: 3000, now: now),
                      self.waiting < AudienceServer.maxWaiting else {
                    self.send(c, .error(429, "busy"))
                    return
                }
                if (req.method == "GET" || req.method == "HEAD") && (req.path == "/" || req.path == "/index.html") {
                    self.send(c, AudienceServer.page)
                    return
                }
                self.waiting += 1
                onMain {
                    let resp = AudienceRoom.shared.respond(req)
                    self.queue.async { self.waiting -= 1; self.send(c, resp) }
                }
            case .bad:
                self.send(c, .error(400, "bad request"))
            case .incomplete:
                if isComplete || error != nil { self.close(c); return }
                self.receive(c, buffer: buf)
            }
        }
    }

    private func send(_ c: NWConnection, _ r: HTTPResponse) {
        c.send(content: r.encoded, contentContext: .finalMessage, isComplete: true,
               completion: .contentProcessed { [weak self] _ in
                   self?.queue.asyncAfter(deadline: .now() + 0.2) { self?.close(c) }
               })
    }

    override func report(_ s: String) {
        onMain { AudienceRoom.shared.status = s }
    }
}

/// Runs the audience server while the library asks for it, and knows the address to give the room.
@MainActor
final class AudienceHost {
    static let shared = AudienceHost()

    private let server = AudienceServer()
    private var started = false
    private var running: Int?

    private var settings: CompanionSettings { Store.shared.show.control.companion }

    func start() {
        guard !started else { return }
        started = true
        watch()
    }

    private func watch() {
        withObservationTracking { _ = Store.shared.show.control.companion } onChange: {
            DispatchQueue.main.async { MainActor.assumeIsolated { AudienceHost.shared.watch() } }
        }
        apply()
    }

    func apply() {
        let s = settings
        AudienceServer.allowLAN(s.lan)
        AudienceServer.behindTunnel(!s.publicAddress.trimmingCharacters(in: .whitespaces).isEmpty)
        server.revalidate()
        let want: Int? = s.enabled && s.builtIn ? s.port : nil
        guard want != running else { return }
        if running != nil { server.stop(); AudienceRoom.shared.reset() }
        running = want
        if let port = want { server.start(port: port, udp: false) }
    }

    /// The address the room opens: the public one when a tunnel has it, or this Mac's on the network when the
    /// page is open to it. Nil when only this Mac can reach the page.
    static func link(_ s: CompanionSettings, localAddress given: String? = nil) -> String? {
        let localAddress = given ?? AudienceHost.localAddress()
        let pub = s.publicAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        if !pub.isEmpty { return pub.contains("://") ? pub : "https://" + pub }
        guard s.lan, let ip = localAddress else { return nil }
        return "http://\(ip):\(s.port)/"
    }

    /// This Mac's address on the local network, the one a phone on the same Wi-Fi reaches.
    static func localAddress() -> String? {
        let all = NetAccess.localAddresses().filter { $0.split(separator: ".").count == 4 && !$0.hasPrefix("127.") && !$0.hasPrefix("169.254.") }
        return all.sorted().first { $0.hasPrefix("192.168.") || $0.hasPrefix("10.") || $0.hasPrefix("172.") } ?? all.sorted().first
    }
}
