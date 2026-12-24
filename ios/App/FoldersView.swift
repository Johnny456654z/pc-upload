import SwiftUI

struct FoldersTab: View {
    var body: some View {
        NavigationStack {
            FolderScreen(folder: nil)
                .navigationDestination(for: RemoteFolder.self) { FolderScreen(folder: $0) }
        }
    }
}

/// The main folder and every folder inside it use this same screen.
struct FolderScreen: View {
    let folder: RemoteFolder?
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
            .background(Color(.systemGroupedBackground))
            .navigationTitle(folder?.name ?? connection.info?.mainFolder ?? "Folders")
            .navigationBarTitleDisplayMode(folder == nil ? .large : .inline)
            .toolbar {
                if listing != nil {
                    Button("New folder", systemImage: "folder.badge.plus") { startNaming() }
                        .accessibilityIdentifier("newFolder")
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
                VStack(alignment: .leading, spacing: 16) {
                    if folder == nil { PCCard() }
                    if let batch = engine.current { UploadBanner(batch: batch) }
                    if let folder { FolderHeader(folder: folder, files: listing.files) }
                    if listing.folders.isEmpty {
                        if folder == nil { firstFolder }
                    } else {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 14)], spacing: 14) {
                            ForEach(listing.folders) { FolderTile(folder: $0) }
                        }
                    }
                }
                .padding(16)
            }
            .refreshable { await load() }
            .safeAreaInset(edge: .bottom) {
                if let folder {
                    Button { model.picking = PickTarget(path: folder.path) } label: {
                        Label("Add photos and videos", systemImage: "plus").frame(maxWidth: .infinity)
                    }
                    .mainAction()
                    .accessibilityIdentifier("addMedia")
                    .padding(.horizontal, 20).padding(.bottom, 10)
                }
            }
        } else {
            NotConnected(message: error)
        }
    }

    private var firstFolder: some View {
        ContentUnavailableView {
            Label("No folders yet", systemImage: "folder")
        } description: {
            Text("Create your first one, like Vacation or Family. It appears on your PC right away.")
        } actions: {
            Button("Create folder") { startNaming() }.mainAction()
        }
        .padding(.top, 40)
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

private struct PCCard: View {
    @Environment(PCConnection.self) private var connection

    var body: some View {
        if let info = connection.info {
            HStack(spacing: 14) {
                Image(systemName: "desktopcomputer").font(.title2).foregroundStyle(.tint).frame(width: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text(info.name).font(.headline)
                    Text("\(info.freeBytes.fileSize) free").font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                Label("Connected", systemImage: "checkmark.circle.fill")
                    .font(.subheadline.weight(.medium)).foregroundStyle(.tint)
            }
            .card()
            .accessibilityElement(children: .combine)
        }
    }
}

private struct FolderHeader: View {
    let folder: RemoteFolder
    let files: Int

    var body: some View {
        HStack(spacing: 16) {
            FolderBadge(path: folder.path, size: 64)
            VStack(alignment: .leading, spacing: 2) {
                Text(folder.name).font(.title2.bold())
                Text(files == 0 ? "Nothing here yet" : "^[\(files) file](inflect: true) on your PC").foregroundStyle(.secondary)
            }
        }
        .card()
    }
}

private struct FolderTile: View {
    let folder: RemoteFolder
    @Environment(AppModel.self) private var model

    var body: some View {
        NavigationLink(value: folder) {
            VStack(alignment: .leading, spacing: 0) {
                Image(systemName: "folder.fill").font(.system(size: 34)).foregroundStyle(.white)
                Spacer(minLength: 22)
                Text(folder.name).font(.headline).lineLimit(2).multilineTextAlignment(.leading)
                Text(detail).font(.subheadline).opacity(0.9)
            }
            .foregroundStyle(.white)
            .padding(16)
            .frame(maxWidth: .infinity, minHeight: 140, alignment: .leading)
            .background(Theme.color(for: folder.path).gradient, in: .rect(cornerRadius: 24, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("folder-\(folder.name)")
        // Straight to the photo picker, without opening the folder first.
        .overlay(alignment: .topTrailing) {
            Button { model.picking = PickTarget(path: folder.path) } label: {
                Image(systemName: "plus")
                    .font(.headline).foregroundStyle(.white)
                    .frame(width: 36, height: 36)
                    .background(.white.opacity(0.25), in: .circle)
                    .frame(width: 56, height: 56)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Add photos to \(folder.name)")
            .accessibilityIdentifier("add-\(folder.name)")
        }
    }

    private var detail: AttributedString {
        if folder.files == 0 && folder.folders > 0 { return AttributedString(localized: "^[\(folder.folders) folder](inflect: true)") }
        return folder.files == 0 ? "Empty" : AttributedString(localized: "^[\(folder.files) file](inflect: true)")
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
                    Text(engine.paused ? "Paused" : "Sending to \(batch.title)").font(.headline)
                    Spacer()
                    Text(engine.fraction(batch), format: .percent.precision(.fractionLength(0))).monospacedDigit()
                    Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.tertiary)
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
        Group {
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
                    Button("Connection settings") { model.tab = .settings }
                }
            } else if let message {
                ContentUnavailableView("Couldn't load folders", systemImage: "folder.badge.questionmark", description: Text(message))
            } else {
                VStack(spacing: 16) {
                    ProgressView().controlSize(.large)
                    Text("Looking for your PC").foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
