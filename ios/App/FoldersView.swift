import SwiftUI

struct FoldersTab: View {
    @State private var path: [RemoteFolder] = []

    var body: some View {
        NavigationStack(path: $path) {
            FolderScreen(folder: nil) { path.append($0) }
                .navigationDestination(for: RemoteFolder.self) { FolderScreen(folder: $0) { path.append($0) } }
        }
    }
}

/// The main folder and every folder inside it use this same screen.
/// Tapping a folder goes straight to choosing photos for it.
struct FolderScreen: View {
    let folder: RemoteFolder?
    let open: (RemoteFolder) -> Void
    @Environment(AppModel.self) private var model
    @Environment(PCConnection.self) private var connection
    @Environment(UploadEngine.self) private var engine
    @State private var listing: FolderListing?
    @State private var error: String?
    @State private var naming = false
    @State private var newName = ""
    @State private var createError: String?

    private var path: String { folder?.path ?? "" }

    var body: some View {
        content
            .navigationTitle(folder?.name ?? "PC")
            .navigationBarTitleDisplayMode(.inline)
            .barTitleHidden(folder == nil) // The PC's name is on the screen itself.
            .toolbar {
                if listing != nil {
                    ToolbarItem(placement: .primaryAction) {
                        Button("New folder", systemImage: "plus") { startNaming() }.accessibilityIdentifier("newFolder")
                    }
                }
            }
        .alert("New folder", isPresented: $naming) {
            TextField("Name", text: $newName)
            Button("Cancel", role: .cancel) {}
            Button("Create") { create() }
        } message: {
            Text(folder.map { "Created on your PC inside \($0.name)." } ?? "Created on your PC.")
        }
        .alert("Couldn't create the folder", isPresented: .constant(createError != nil)) {
            Button("OK") { createError = nil }
        } message: { Text(createError ?? "") }
        // Loads again when the PC reconnects and as batches finish.
        .task(id: "\(connection.isConnected)-\(engine.current?.id.uuidString ?? "")") { await load() }
    }

    @ViewBuilder private var content: some View {
        if let listing {
            List {
                if folder == nil {
                    Section {
                        LiveChrome(place: .pc, busy: engine.isWorking).frame(height: 250).plainRow()
                        VStack(alignment: .leading, spacing: 3) {
                            Text(connection.info?.name ?? "Your PC").font(.largeTitle.bold()).lineLimit(1).minimumScaleFactor(0.6)
                            HStack(spacing: 7) {
                                Circle().fill(connection.info == nil ? .orange : .green).frame(width: 8, height: 8)
                                Text(connection.info.map { "Connected, \($0.freeBytes.fileSize) free" } ?? "Reconnecting")
                                    .font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                        .accessibilityElement(children: .combine)
                        .padding(.bottom, 16) // The list's rounded corner would cut into the dot.
                        .plainRow()
                    }
                }
                if let batch = engine.current { Section { UploadBanner(batch: batch) } }
                if listing.folders.isEmpty {
                    Section {
                        Text(folder == nil ? "Tap + to create your first folder, like Vacation or Family. It appears on your PC right away." : "No folders in here.")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                } else {
                    Section { ForEach(listing.folders) { FolderRow(folder: $0, open: open) } }
                }
            }
            .contentMargins(.top, 0, for: .scrollContent)
            .refreshable { await load() }
            .safeAreaInset(edge: .bottom) {
                if let folder {
                    Button { model.picking = PickTarget(path: folder.path) } label: {
                        Text("Add photos to \(folder.name)").lineLimit(1).frame(maxWidth: .infinity)
                    }
                    .mainAction()
                    .accessibilityIdentifier("addMedia")
                    .padding(.horizontal, 20).padding(.vertical, 10)
                }
            }
        } else {
            NotConnected(message: error)
        }
    }

    private func startNaming() {
        newName = ""
        naming = true
    }

    private func load() async {
        guard let client = connection.client else {
            listing = nil
            return
        }
        do {
            let fresh = try await client.list(path)
            withAnimation(listing == nil ? nil : .snappy) { listing = fresh }
            error = nil
        } catch is CancellationError {
        } catch {
            if listing == nil { self.error = error.localizedDescription }
        }
    }

    private func create() {
        let name = newName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, let client = connection.client else { return }
        Task {
            do {
                _ = try await client.createFolder(name, in: path)
                await load()
            } catch { createError = error.localizedDescription }
        }
    }
}

private struct FolderRow: View {
    let folder: RemoteFolder
    let open: (RemoteFolder) -> Void
    @Environment(AppModel.self) private var model
    @Environment(UploadEngine.self) private var engine

    var body: some View {
        // A folder that has folders opens first. Any other goes straight to choosing photos.
        Button { folder.folders > 0 ? open(folder) : pick() } label: {
            HStack(spacing: 14) {
                FolderPicture(path: folder.path)
                Text(folder.name).foregroundStyle(Color.primary).lineLimit(1)
                Spacer(minLength: 8)
                Text(folder.files, format: .number).foregroundStyle(Color.secondary).monospacedDigit()
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Color(.tertiaryLabel))
            }
            .contentShape(.rect)
        }
        .accessibilityLabel(folder.name)
        .accessibilityValue("\(folder.files) files")
        .accessibilityHint(folder.folders > 0 ? "Opens the folder" : "Choose photos to send here")
        .accessibilityIdentifier("folder-\(folder.name)")
        .contextMenu {
            Button("Add photos", systemImage: "photo.badge.plus") { pick() }
            Button("Open folder", systemImage: "folder") { open(folder) }
        }
    }

    private func pick() { model.picking = PickTarget(path: folder.path) }
}

/// The last photo you sent there, or a plain folder until there is one.
struct FolderPicture: View {
    let path: String
    @Environment(UploadEngine.self) private var engine

    var body: some View {
        ZStack {
            SymbolTile(symbol: "folder.fill")
            if let photo = engine.lastPhoto[path] { Thumbnail(assetID: photo, size: 40, placeholder: .clear) }
        }
    }
}

/// A centred title and explanation, under the metal.
struct ScreenTitle: View {
    let title: String
    let detail: String

    var body: some View {
        VStack(spacing: 5) {
            Text(title).font(.title2.bold())
            Text(detail).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
    }
}

private struct UploadBanner: View {
    let batch: UploadBatch
    @Environment(AppModel.self) private var model
    @Environment(UploadEngine.self) private var engine

    var body: some View {
        Button { model.tab = .uploads } label: {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(engine.paused ? "Paused" : "Sending to \(batch.title)").font(.headline).lineLimit(1)
                    Spacer()
                    Text(engine.fraction(batch), format: .percent.precision(.fractionLength(0))).monospacedDigit()
                }
                ProgressView(value: engine.fraction(batch))
            }
            .foregroundStyle(Color.primary)
            .padding(.vertical, 4)
        }
    }
}

/// Searching, or a plain explanation of what's wrong and what to do.
struct NotConnected: View {
    var message: String?
    @Environment(AppModel.self) private var model
    @Environment(PCConnection.self) private var connection
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(spacing: 0) {
            LiveChrome(place: .pc, busy: isAsking).frame(minHeight: 160, maxHeight: 290)
            if case .found(let candidates) = connection.state {
                FoundPCs(connection: connection, candidates: candidates)
            } else if case .asking(let candidate) = connection.state {
                AskingView(candidate: candidate, cancel: connection.stopAsking)
            } else if case .failed(let problem) = connection.state {
                ContentUnavailableView {
                    Label(title(problem), systemImage: problem == .refused ? "hand.raised" : "wifi.exclamationmark")
                } description: {
                    Text(problem.localizedDescription)
                } actions: {
                    if problem == .localNetworkBlocked {
                        Button("Open iPhone Settings") { openURL(URL(string: UIApplication.openSettingsURLString)!) }.mainAction()
                    } else {
                        Button("Try again") { Task { await connection.reconnect() } }.mainAction()
                    }
                    Button("Connection settings") { model.tab = .settings }.quietAction()
                }
            } else if let message {
                ContentUnavailableView("Couldn't load folders", systemImage: "folder.badge.questionmark", description: Text(message))
            } else {
                ScreenTitle(title: "Your PC", detail: "Looking for it")
                Spacer()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var isAsking: Bool {
        if case .asking = connection.state { return true }
        return false
    }

    private func title(_ problem: PCError) -> String {
        switch problem {
        case .refused: "Not allowed"
        case .noAnswer: "No answer from your PC"
        case .notAllowed: "Connect again"
        case .localNetworkBlocked: "Local network is off"
        default: "PC not found"
        }
    }
}
