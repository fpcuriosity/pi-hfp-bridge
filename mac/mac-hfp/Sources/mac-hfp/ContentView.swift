import SwiftUI

struct ContentView: View {
    @ObservedObject var model: AppModel
    @State private var number = ""
    @State private var search = ""

    var body: some View {
        VStack(spacing: 16) {
            statusHeader
            if !model.connected, !model.bridges.isEmpty { bridgePicker }
            if model.callState != "idle" { callBanner }
            Divider()
            if !model.contacts.isEmpty {
                contactsSection
                Divider()
            }
            dialpad
        }
        .padding(20)
        .frame(width: 300)
    }

    private var contactsSection: some View {
        VStack(spacing: 8) {
            TextField("Search \(model.contacts.count) contacts", text: $search)
                .textFieldStyle(.roundedBorder)
            if !filtered.isEmpty {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(filtered) { contact in
                            Button {
                                model.dial(contact.number); search = ""
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(contact.name.isEmpty ? contact.number : contact.name)
                                        if !contact.name.isEmpty {
                                            Text(contact.number).font(.caption).foregroundStyle(.secondary)
                                        }
                                    }
                                    Spacer()
                                    Image(systemName: "phone").foregroundStyle(.green)
                                }
                                .padding(.vertical, 5).padding(.horizontal, 6)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            Divider()
                        }
                    }
                }
                .frame(height: 160)
                .background(Color.secondary.opacity(0.06))
                .cornerRadius(6)
            }
        }
    }

    private var filtered: [Contact] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return [] }
        let digits = q.filter(\.isNumber)
        return Array(model.contacts.filter { c in
            c.name.lowercased().contains(q)
            || (!digits.isEmpty && c.number.filter(\.isNumber).contains(digits))
        }.prefix(40))
    }

    private var statusHeader: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(model.connected ? Color.green : Color.secondary)
                .frame(width: 10, height: 10)
            Text(model.connected
                 ? (model.currentBridgeName ?? "Connected")
                 : (model.bridges.isEmpty ? "Searching for bridge…" : "Not connected"))
                .font(.headline)
            Spacer()
        }
    }

    private var bridgePicker: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Bridges").font(.caption).foregroundStyle(.secondary)
            ForEach(model.bridges, id: \.id) { bridge in
                Button(bridge.name) { model.select(bridge) }
                    .buttonStyle(.link)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var callBanner: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(callTitle).font(.caption).foregroundStyle(.secondary)
                Text(model.callName ?? model.callNumber ?? "Unknown").font(.headline)
            }
            Spacer()
            if model.callState == "active" {
                Button { model.muted.toggle() } label: {
                    Image(systemName: model.muted ? "mic.slash.fill" : "mic.fill")
                }
                .tint(model.muted ? .red : .accentColor)
                .help(model.muted ? "Unmute" : "Mute")
            }
            if model.callState == "ringing" {
                Button("Answer") { model.answer() }.tint(.green)
            }
            Button("Hang Up") { model.hangup() }.tint(.red)
        }
        .padding(10)
        .background(Color.secondary.opacity(0.12))
        .cornerRadius(8)
    }

    private var dialpad: some View {
        VStack(spacing: 12) {
            TextField("Enter number", text: $number)
                .textFieldStyle(.roundedBorder)
                .font(.title2)
                .multilineTextAlignment(.center)

            ForEach([["1", "2", "3"], ["4", "5", "6"], ["7", "8", "9"], ["*", "0", "#"]], id: \.self) { row in
                HStack(spacing: 12) {
                    ForEach(row, id: \.self) { key in
                        Button(key) { number.append(key) }
                            .frame(width: 60, height: 44)
                            .font(.title2)
                    }
                }
            }

            HStack {
                Button { if !number.isEmpty { number.removeLast() } } label: {
                    Image(systemName: "delete.left")
                }
                .disabled(number.isEmpty)
                Spacer()
                Button {
                    model.dial(number); number = ""
                } label: {
                    Label("Call", systemImage: "phone.fill")
                }
                .buttonStyle(.borderedProminent)
                .tint(.green)
                .disabled(!model.connected || number.isEmpty)
            }
        }
    }

    private var callTitle: String {
        switch model.callState {
        case "ringing": return "Incoming call"
        case "outgoing": return "Calling…"
        case "active": return "On call"
        default: return ""
        }
    }
}
