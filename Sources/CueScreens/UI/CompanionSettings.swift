import SwiftUI

/// The audience companion's settings: the keyMaster server and room, the access token (kept in the keychain),
/// what it may draw and on which screens, and a test that needs no server.
struct KeyMasterCompanionSection: View {
    var store = Store.shared
    var companion = KeyMasterCompanion.shared
    @State private var token = ""
    @State private var hasToken = Keychain.get(Keychain.keyMaster) != nil

    static let about = "People in the room open the keyMaster companion on their phones. Their likes rise as hearts over the slides, the open poll shows its live count and an approved question comes up, on the screens chosen here. Only read from the server: nothing in keyMaster is changed."

    private func edit(_ body: @escaping (inout CompanionSettings) -> Void) {
        store.editShow { body(&$0.control.companion) }
        companion.apply()
    }

    var body: some View {
        let c = store.show.control.companion
        let audience = store.show.screens.filter { $0.role == .audience }
        VStack(alignment: .leading, spacing: 8) {
            Toggle("Show the audience companion", isOn: Binding(get: { c.enabled }, set: { v in edit { $0.enabled = v } }))
                .toggleStyle(.switch).controlSize(.small).font(Signal.bodySm)
            row("Server") {
                TextField("https://keymaster.example.org", text: Binding(get: { c.server }, set: { v in edit { $0.server = v } }))
                    .textFieldStyle(.roundedBorder).font(Signal.sans(11))
                    .help("The keyMaster server's web address. Its socket (wss://…/ws) is worked out from it.")
            }
            row("Room") {
                TextField("default", text: Binding(get: { c.room }, set: { v in edit { $0.room = v } }))
                    .textFieldStyle(.roundedBorder).font(Signal.sans(11))
                    .help("The id of the keyMaster presentation the audience joined.")
            }
            row("Token") {
                if hasToken {
                    Text("Saved in the keychain").font(Signal.sans(11)).foregroundStyle(Signal.inkMuted)
                    Button("Remove") { Keychain.set(Keychain.keyMaster, ""); Keychain.set(Keychain.keyMasterHost, ""); hasToken = false; companion.tokenChanged() }
                        .controlSize(.small)
                } else {
                    SecureField("Operator token, or a session cookie (name=value)", text: $token)
                        .textFieldStyle(.roundedBorder).font(Signal.sans(11))
                        .help("An operator token from keyMaster, or the session cookie of a signed in operator. Kept in this Mac's login keychain, never in the library.")
                    Button("Save") {
                        Keychain.set(Keychain.keyMaster, token)
                        // Kept with the server it is for: it is sent to no other.
                        Keychain.set(Keychain.keyMasterHost, store.show.control.companion.socketURL?.host?.lowercased() ?? "")
                        hasToken = Keychain.get(Keychain.keyMaster) != nil
                        token = ""
                        companion.tokenChanged()
                    }
                    .controlSize(.small).disabled(token.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            HStack(spacing: 14) {
                Toggle("Hearts", isOn: Binding(get: { c.hearts }, set: { v in edit { $0.hearts = v } }))
                Toggle("Polls", isOn: Binding(get: { c.poll }, set: { v in edit { $0.poll = v } }))
                Toggle("Approved questions", isOn: Binding(get: { c.comments }, set: { v in edit { $0.comments = v } }))
            }
            .toggleStyle(.checkbox).controlSize(.small).font(Signal.sans(11))
            if audience.count > 1 {
                HStack(spacing: 14) {
                    Text("Screens").font(Signal.sans(11)).foregroundStyle(Signal.inkMuted)
                    ForEach(audience) { s in
                        Toggle(s.name, isOn: Binding(get: { c.screens.isEmpty || c.screens.contains(s.id) }, set: { on in
                            edit { st in
                                // Every screen is the empty list, so a screen added later shows it too.
                                var chosen = Set(st.screens.isEmpty ? audience.map(\.id) : st.screens)
                                if on { chosen.insert(s.id) } else { chosen.remove(s.id) }
                                st.screens = chosen.count == audience.count ? [] : audience.map(\.id).filter(chosen.contains)
                            }
                        }))
                        // Leaving every screen out would read as every screen: the last one stays on.
                        .disabled(c.screens.count == 1 && c.screens.contains(s.id))
                    }
                }
                .toggleStyle(.checkbox).controlSize(.small).font(Signal.sans(11))
            }
            HStack(spacing: 10) {
                Button("Test hearts") { companion.testHearts() }
                    .controlSize(.small)
                    .help("Sends a few hearts up the screens that show the companion. Needs no server.")
                Text(c.enabled ? companion.status : "Off").font(Signal.mono(10)).foregroundStyle(Signal.inkSubtle).lineLimit(1)
                if companion.likes > 0 { Text("\(companion.likes) likes").font(Signal.mono(10)).foregroundStyle(Signal.inkMuted) }
            }
        }
    }

    private func row<Content: View>(_ label: String, @ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 6) {
            Text(label).font(Signal.sans(11)).foregroundStyle(Signal.inkMuted).frame(width: 52, alignment: .leading)
            content()
        }
    }
}
