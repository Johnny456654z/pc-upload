import AppIntents
import SwiftUI

struct SettingsView: View {
    @Environment(PCConnection.self) private var connection
    @State private var autoFind = AppConfig.autoFind
    @State private var address = AppConfig.manualAddress
    @State private var remembered = Remembered.all
    @State private var testing = false
    @AppStorage("livePhotos") private var livePhotos = true
    @AppStorage("edits") private var edits = true
    @AppStorage("keepAwake") private var keepAwake = true

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 14) {
                        Image(systemName: "desktopcomputer").font(.title2).foregroundStyle(.tint).frame(width: 36)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(connection.info?.name ?? "Your PC").font(.headline)
                            Text(status).font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                    Button { test() } label: {
                        HStack {
                            Text("Test connection")
                            Spacer()
                            if testing { ProgressView() }
                        }
                    }
                    .disabled(testing)
                }

                Section {
                    Toggle("Find my PC automatically", isOn: $autoFind)
                    if !autoFind {
                        LabeledContent("PC address") {
                            TextField("192.168.1.20", text: $address)
                                .multilineTextAlignment(.trailing).keyboardType(.numbersAndPunctuation)
                                .textInputAutocapitalization(.never).autocorrectionDisabled()
                                .onSubmit(test)
                        }
                    }
                } header: {
                    Text("Connection")
                } footer: {
                    Text("If your PC can't be found, turn this off and type the address shown in the receiver window.")
                }

                if !remembered.isEmpty {
                    Section {
                        ForEach(remembered) { Text($0.name) }
                            .onDelete { rows in
                                for row in rows { Remembered.remove(remembered[row].id) }
                                remembered = Remembered.all
                                Task { await connection.reconnect() }
                            }
                    } header: {
                        Text("Remembered devices")
                    } footer: {
                        Text("Swipe to forget one. It will need to be allowed again.")
                    }
                }

                Section {
                    Toggle("Live Photo videos", isOn: $livePhotos)
                    Toggle("Edited copies", isOn: $edits)
                } header: {
                    Text("What to send")
                } footer: {
                    Text("Originals are always sent in full quality. Edited photos also get a second file with your changes.")
                }

                Section {
                    Toggle("Keep screen on while uploading", isOn: $keepAwake)
                } footer: {
                    Text("Big uploads are fastest with the app open and your iPhone charging.")
                }

                Section {
                    ShortcutsLink().shortcutsLinkStyle(.automatic).frame(maxWidth: .infinity)
                        .listRowBackground(Color.clear)
                } footer: {
                    Text("Use PC Upload in the Shortcuts app, for example to send new photos when you start charging.")
                }
            }
            .navigationTitle("Settings")
            .onAppear { remembered = Remembered.all }
            .onChange(of: autoFind) { test() }
            .onChange(of: livePhotos) { Task { await SizeIndex.shared.forget() } }
            .onChange(of: edits) { Task { await SizeIndex.shared.forget() } }
        }
    }

    private var status: String {
        switch connection.state {
        case .searching: "Looking for it"
        case .found(let candidates): "Found \(candidates.first?.peer.name ?? "it"). Connect from the PC tab."
        case .asking: "Waiting for Allow on your PC"
        case .connected(let info): "Connected, \(info.freeBytes.fileSize) free"
        case .failed(let error): error.localizedDescription
        }
    }

    private func test() {
        AppConfig.autoFind = autoFind
        AppConfig.manualAddress = address
        testing = true
        Task {
            await connection.reconnect()
            testing = false
        }
    }
}
