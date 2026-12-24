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
        Group {
            if let folder {
                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.black)
                    .navigationTitle(folder.name)
                    .navigationBarTitleDisplayMode(.inline)
            } else {
                content.mainScreen(title: "Folders")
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
            ScrollView {
                VStack(spacing: 0) {
                    if folder == nil {
                        LiveChrome(place: .pc, busy: engine.isWorking).frame(height: 290).padding(.horizontal, -24)
                        ScreenTitle(title: connection.info?.name ?? "Your PC",
                                    detail: connection.info.map { "Connected, \($0.freeBytes.fileSize) free" } ?? "Reconnecting")
                            .padding(.bottom, 20)
                    }
                    if let batch = engine.current { UploadBanner(batch: batch).padding(.vertical, 8) }
                    if listing.folders.isEmpty, folder == nil {
                        Text("Create your first folder, like Vacation or Family. It appears on your PC right away.")
                            .font(.subheadline).foregroundStyle(Theme.quiet).multilineTextAlignment(.center).padding(.bottom, 12)
                    }
                    ForEach(listing.folders) { FolderRow(folder: $0, open: open) }
                    Button { startNaming() } label: {
                        HStack(spacing: 15) {
                            SymbolTile(symbol: "plus")
                            Text("New folder").font(.title3.weight(.semibold)).foregroundStyle(Theme.quiet)
                            Spacer()
                        }
                        .frame(minHeight: 74)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("newFolder")
                }
                .padding(.horizontal, 24).padding(.bottom, 20)
            }
            .refreshable { await load() }
            .safeAreaInset(edge: .bottom) {
                if let folder {
                    Button { model.picking = PickTarget(path: folder.path) } label: {
                        Text("Add to \(folder.name)").lineLimit(1).frame(maxWidth: .infinity)
                    }
                    .mainAction()
                    .accessibilityIdentifier("addMedia")
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(.black)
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
        HStack(spacing: 0) {
            Button { model.picking = PickTarget(path: folder.path) } label: {
                HStack(spacing: 15) {
                    FolderPicture(path: folder.path)
                    Text(folder.name).font(.title3.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7)
                    Spacer(minLength: 8)
                    if folder.files > 0 || folder.folders == 0 {
                        Text(folder.files, format: .number).font(.subheadline).foregroundStyle(Theme.quiet).monospacedDigit()
                    }
                }
                .frame(minHeight: 74)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(folder.name)
            .accessibilityValue("\(folder.files) files")
            .accessibilityHint("Choose photos to send here")
            .accessibilityIdentifier("folder-\(folder.name)")
            if folder.folders > 0 {
                Button { open(folder) } label: {
                    Image(systemName: "chevron.right").font(.subheadline.bold()).foregroundStyle(Theme.quiet)
                        .frame(width: 44, height: 74, alignment: .trailing).contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Folders in \(folder.name)")
            }
        }
        .contextMenu {
            Button("Add photos", systemImage: "plus") { model.picking = PickTarget(path: folder.path) }
            Button("Open folder", systemImage: "folder") { open(folder) }
        }
    }
}

/// The last photo you sent there, or a plain folder until there is one.
struct FolderPicture: View {
    let path: String
    @Environment(UploadEngine.self) private var engine

    var body: some View {
        ZStack {
            SymbolTile(symbol: "folder.fill")
            if let photo = engine.lastPhoto[path] { Thumbnail(assetID: photo, size: 52, placeholder: .clear) }
        }
    }
}

/// The big name under the metal.
struct ScreenTitle: View {
    let title: String
    let detail: String

    var body: some View {
        VStack(spacing: 5) {
            Text(title).font(.system(size: 30, weight: .bold)).lineLimit(1).minimumScaleFactor(0.5)
            Text(detail).font(.subheadline).foregroundStyle(Theme.quiet).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
    }
}

extension View {
    /// A tab's own screen: black, with the metal at the top instead of a title bar.
    func mainScreen(title: String) -> some View {
        frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.black)
            // Keeps scrolled content from showing behind the clock.
            .safeAreaInset(edge: .top, spacing: 0) { Color.black.frame(height: 1).background(.black, ignoresSafeAreaEdges: .top) }
            .navigationTitle(title)
            .toolbar(.hidden, for: .navigationBar)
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
            .card()
        }
        .buttonStyle(.plain)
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
