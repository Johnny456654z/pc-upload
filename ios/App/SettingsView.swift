import AppIntents
import SwiftUI

struct SettingsView: View {
    @Environment(PCConnection.self) private var connection
    @State private var autoFind = AppConfig.autoFind
    @State private var address = AppConfig.manualAddress
    @State private var key = AppConfig.key
    @State private var showKey = false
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
                    LabeledContent("Secret key") {
                        HStack {
                            Group {
                                if showKey { TextField("Key", text: $key) } else { SecureField("Key", text: $key) }
                            }
                            .multilineTextAlignment(.trailing).autocorrectionDisabled()
                            .textInputAutocapitalization(.characters).onSubmit(test)
                            Button(showKey ? "Hide key" : "Show key", systemImage: showKey ? "eye.slash" : "eye") { showKey.toggle() }
                                .labelStyle(.iconOnly).buttonStyle(.borderless)
                        }
                    }
                } header: {
                    Text("Connection")
                } footer: {
                    Text("Both are shown in the receiver window on your PC. You only need them if you change PCs or it can't be found.")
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
            .onChange(of: autoFind) { test() }
            .onChange(of: livePhotos) { Task { await SizeIndex.shared.forget() } }
            .onChange(of: edits) { Task { await SizeIndex.shared.forget() } }
        }
    }

    private var status: String {
        switch connection.state {
        case .searching: "Looking for it"
        case .connected(let info): "Connected, \(info.freeBytes.fileSize) free"
        case .failed(let error): error.localizedDescription
        }
    }

    private func test() {
        AppConfig.autoFind = autoFind
        AppConfig.manualAddress = address
        AppConfig.key = key
        testing = true
        Task {
            await connection.reconnect()
            testing = false
        }
    }
}
