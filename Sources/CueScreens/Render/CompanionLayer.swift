import SwiftUI

// MARK: - The audience companion, drawn
//
// What `KeyMasterCompanion` holds, drawn over everything else on an audience screen: rising hearts, the open
// poll and an approved question. Like the text builds, nothing here animates by itself: every position is worked
// out from a time (`buildNow`), so a window drawing on a timeline and a video output drawing frame by frame show
// the same thing.

/// What one screen shows of the companion, taken on the main actor just before drawing.
struct CompanionSnapshot: Equatable {
    var hearts: [KeyMasterCompanion.Heart] = []
    var poll: KeyMasterCompanion.Poll?
    var comment: KeyMasterCompanion.Comment?

    /// Seconds a poll or a question takes to fade in.
    static let fade = 0.35

    /// Until when it keeps moving: the last heart's flight, or a card still fading in. Nil when nothing moves.
    var movingUntil: Date? {
        var ends = hearts.map { $0.start.addingTimeInterval(KeyMasterCompanion.heartLife + 0.1) }
        if let p = poll { ends.append(p.shownAt.addingTimeInterval(Self.fade + 0.05)) }
        if let c = comment { ends.append(c.shownAt.addingTimeInterval(Self.fade + 0.05)) }
        return ends.max()
    }

    /// Nil when this screen shows nothing of it: a stage screen, a screen left out in Settings, or nothing up.
    /// Test hearts show with the companion off, so a screen can be checked before the server is set up.
    @MainActor static func take(screenID: UUID, now: Date = Date()) -> CompanionSnapshot? {
        let store = Store.shared, companion = KeyMasterCompanion.shared
        let s = store.show.control.companion
        // Read first, so a view that draws nothing yet is still told when something comes up.
        let hearts = companion.hearts, poll = companion.poll, comment = companion.comment
        guard let screen = store.show.screens.first(where: { $0.id == screenID }), screen.role == .audience,
              s.screens.isEmpty || s.screens.contains(screenID) else { return nil }
        var out = CompanionSnapshot()
        if s.hearts { out.hearts = hearts.filter { now.timeIntervalSince($0.start) < KeyMasterCompanion.heartLife } }
        if s.enabled, s.poll { out.poll = poll }
        if s.enabled, s.comments { out.comment = comment }
        return out.hearts.isEmpty && out.poll == nil && out.comment == nil ? nil : out
    }
}

/// Where a heart is `t` seconds after its like, on the 1920 by 1080 canvas.
struct HeartFlight: Equatable {
    var x: Double
    var y: Double
    var opacity: Double
    var scale: Double

    init(seed: UInt64, t: Double) {
        let life = KeyMasterCompanion.heartLife
        let p = max(0, min(1, t / life))
        var g = Mix(state: seed)
        let column = g.unit(), depth = g.unit(), swing = g.unit(), side = g.unit() < 0.5 ? -1.0 : 1.0, back = g.unit(), size = g.unit()
        // Starts low, anywhere across the width, and rises a little over a quarter of the height, fast at first.
        let rise = 1 - pow(1 - p, 3)
        let amp = (10 + 22 * swing) * side
        let sway = Self.curve(p, [(0, 0), (0.5, amp), (0.84, -amp * (0.25 + 0.25 * back)), (1, 0)])
        x = canvasSize.width * (0.04 + 0.92 * column) + sway
        y = canvasSize.height * (1 - (0.08 + 0.14 * depth)) - canvasSize.height * 0.28 * rise
        // In quickly, held, then a slow fade.
        opacity = t < 0 || t >= life ? 0 : Self.curve(p, [(0, 0), (0.08, 1), (0.46, 1), (1, 0)])
        scale = (0.85 + 0.3 * size) * Self.curve(p, [(0, 0.6), (0.12, 1.08), (0.25, 1), (1, 1)])
    }

    /// A value along key points, eased between each pair.
    private static func curve(_ p: Double, _ keys: [(Double, Double)]) -> Double {
        guard let first = keys.first, let last = keys.last else { return 0 }
        if p <= first.0 { return first.1 }
        for (a, b) in zip(keys, keys.dropFirst()) where p <= b.0 {
            let u = (p - a.0) / max(0.0001, b.0 - a.0)
            let e = u * u * (3 - 2 * u)
            return a.1 + (b.1 - a.1) * e
        }
        return last.1
    }

    /// Numbers from a seed, the same on every screen and in every process.
    private struct Mix {
        var state: UInt64
        mutating func unit() -> Double {
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            z ^= z >> 31
            return Double(z >> 11) / Double(1 << 53)
        }
    }
}

/// The companion on the canvas, at the time in `buildNow` (the clock's when there is none).
struct CompanionOverlayView: View {
    var snapshot: CompanionSnapshot
    @Environment(\.buildNow) private var buildNow

    static let pink = Color(.sRGB, red: 1, green: 0.28, blue: 0.42, opacity: 1)

    var body: some View {
        let now = buildNow ?? Date()
        ZStack(alignment: .topLeading) {
            Color.clear
            if let p = snapshot.poll {
                // The slide dims behind the poll, so the room reads the question.
                Color.black.opacity(0.5 * fade(p.shownAt, now))
                CompanionPollCard(poll: p)
                    .frame(width: canvasSize.width * 0.46)
                    .position(x: canvasSize.width / 2, y: canvasSize.height / 2)
                    .opacity(fade(p.shownAt, now))
            }
            if let c = snapshot.comment {
                CompanionCommentCard(comment: c)
                    .frame(width: canvasSize.width * 0.62)
                    .position(x: canvasSize.width / 2, y: canvasSize.height * 0.8)
                    .opacity(fade(c.shownAt, now))
            }
            ForEach(snapshot.hearts) { h in
                let f = HeartFlight(seed: h.seed, t: now.timeIntervalSince(h.start))
                Image(systemName: "heart.fill")
                    .font(.system(size: 84))
                    .foregroundStyle(Self.pink)
                    .shadow(color: .black.opacity(0.35), radius: 8)
                    .scaleEffect(f.scale)
                    .opacity(f.opacity)
                    .position(x: f.x, y: f.y)
            }
        }
        .frame(width: canvasSize.width, height: canvasSize.height, alignment: .topLeading)
        .clipped()
        .allowsHitTesting(false)
    }

    private func fade(_ since: Date, _ now: Date) -> Double {
        max(0, min(1, now.timeIntervalSince(since) / CompanionSnapshot.fade))
    }
}

/// The open poll: the question, and each answer with its share of the votes.
struct CompanionPollCard: View {
    var poll: KeyMasterCompanion.Poll

    var body: some View {
        let total = poll.total
        VStack(alignment: .leading, spacing: 22) {
            if !poll.question.isEmpty {
                Text(poll.question)
                    .font(.system(size: 46, weight: .bold))
                    .foregroundStyle(.white)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(Array(poll.options.enumerated()), id: \.offset) { i, option in
                let n = poll.count(i)
                let share = total > 0 ? Double(n) / Double(total) : 0
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(option).font(.system(size: 32, weight: .medium)).foregroundStyle(.white)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 16)
                        Text("\(Int((share * 100).rounded()))%").font(.system(size: 32, weight: .semibold).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.9))
                    }
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.16))
                        Capsule().fill(CompanionOverlayView.pink).scaleEffect(x: max(0.012, share), y: 1, anchor: .leading)
                    }
                    .frame(height: 14)
                }
            }
            // The number of people who voted, with no word: the room's language is the server's, not this app's.
            Label("\(total)", systemImage: "person.2.fill")
                .font(.system(size: 24, weight: .regular).monospacedDigit()).foregroundStyle(.white.opacity(0.6))
        }
        .padding(44)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 32).fill(Color(.sRGB, red: 0.07, green: 0.08, blue: 0.1, opacity: 0.94)))
        .overlay(RoundedRectangle(cornerRadius: 32).strokeBorder(Color.white.opacity(0.12), lineWidth: 2))
    }
}

/// A question from the room: who asked, and what.
struct CompanionCommentCard: View {
    var comment: KeyMasterCompanion.Comment

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !comment.name.isEmpty {
                Text(comment.name).font(.system(size: 30, weight: .semibold)).foregroundStyle(CompanionOverlayView.pink).lineLimit(1)
            }
            Text(comment.message).font(.system(size: 42, weight: .medium)).foregroundStyle(.white)
                .lineLimit(4).fixedSize(horizontal: false, vertical: true)
        }
        .padding(36)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 28).fill(Color(.sRGB, red: 0.07, green: 0.08, blue: 0.1, opacity: 0.94)))
        .overlay(RoundedRectangle(cornerRadius: 28).strokeBorder(Color.white.opacity(0.12), lineWidth: 2))
    }
}

/// The companion on a screen drawn in a window: fitted like the words, and redrawn on a timeline only while
/// something moves.
struct CompanionWindowLayer: View {
    var screenID: UUID

    var body: some View {
        if let snap = CompanionSnapshot.take(screenID: screenID) {
            TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !((snap.movingUntil ?? .distantPast) > Date()))) { ctx in
                CanvasFit(background: .clear) {
                    CompanionOverlayView(snapshot: snap).environment(\.buildNow, ctx.date)
                }
            }
            .allowsHitTesting(false)
        }
    }
}
