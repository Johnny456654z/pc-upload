import SwiftUI

struct ShareView: View {
    let model: ShareModel

    var body: some View {
        NavigationStack {
            Group {
                switch model.stage {
                case .choosing: FolderChooser(model: model, parent: nil)
                case .sending, .stopped, .done: SendingView(model: model)
                }
            }
            .navigationTitle("Send to PC")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: RemoteFolder.self) { FolderChooser(model: model, parent: $0) }
            .toolbar {
                if model.stage != .done {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { model.cancel() } }
                }
            }
        }
        .tint(Color(red: 0.07, green: 0.55, blue: 0.40))
        .task { await model.connection.connect() }
    }
}

private struct FolderChooser: View {
    let model: ShareModel
    let parent: RemoteFolder?
    @State private var folders: [RemoteFolder]?
    @State private var problem: String?
    @State private var naming = false
    @State private var newName = ""

    var body: some View {
        Group {
            if let folders {
                List {
                    Section("^[\(model.count) item](inflect: true). Where should they go?") {
                        ForEach(folders) { row($0) }
                        Button("New folder", systemImage: "folder.badge.plus") { newName = ""; naming = true }
                    }
                    if let problem { Text(problem).foregroundStyle(.orange) }
                }
            } else if case .failed(let error) = model.connection.state {
                ContentUnavailableView {
                    Label("PC not found", systemImage: "wifi.exclamationmark")
                } description: { Text(error.localizedDescription) } actions: {
                    Button("Try again") { Task { await model.connection.reconnect() } }.mainAction()
                }
            } else {
                ProgressView("Looking for your PC")
            }
        }
        .safeAreaInset(edge: .bottom) {
            if folders != nil {
                Button { model.start() } label: {
                    Text(model.folder.isEmpty ? "Choose a folder" : "Send to \(model.folder.folderName)").frame(maxWidth: .infinity)
                }
                .mainAction()
                .disabled(model.folder.isEmpty)
                .padding(.horizontal, 20).padding(.bottom, 10)
            }
        }
        .alert("New folder", isPresented: $naming) {
            TextField("Name", text: $newName)
            Button("Cancel", role: .cancel) {}
            Button("Create") { create() }
        }
        .task(id: model.connection.isConnected) { await load() }
    }

    private func row(_ folder: RemoteFolder) -> some View {
        HStack(spacing: 12) {
            Button { model.folder = folder.path } label: {
                HStack(spacing: 12) {
                    FolderBadge(path: folder.path, size: 36)
                    Text(folder.name).foregroundStyle(Color.primary)
                    Spacer()
                    if model.folder == folder.path { Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(.tint) }
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(model.folder == folder.path ? .isSelected : [])
            if folder.folders > 0 {
                NavigationLink(value: folder) { EmptyView() }.frame(width: 28).accessibilityLabel("Folders in \(folder.name)")
            }
        }
    }

    private func load() async {
        guard let client = model.connection.client else { return }
        do {
            let found = try await client.list(parent?.path ?? "").folders
            folders = found
            // Forget a remembered folder that's gone from the PC.
            if parent == nil, !model.folder.isEmpty, !found.contains(where: { model.folder == $0.path || model.folder.hasPrefix($0.path + "/") }) {
                model.folder = ""
            }
        } catch is CancellationError {
        } catch { problem = error.localizedDescription }
    }

    private func create() {
        let name = newName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, let client = model.connection.client else { return }
        Task {
            do {
                model.folder = try await client.createFolder(name, in: parent?.path ?? "").path
                problem = nil
                await load()
            } catch { problem = error.localizedDescription }
        }
    }
}

private struct SendingView: View {
    let model: ShareModel

    var body: some View {
        VStack(spacing: 18) {
            Spacer()
            switch model.stage {
            case .done:
                Image(systemName: model.failed.isEmpty ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                    .font(.system(size: 64)).foregroundStyle(model.failed.isEmpty ? AnyShapeStyle(.tint) : AnyShapeStyle(.orange))
                Text("\(model.sent) sent to \(model.folder.folderName)").font(.title2.bold())
                if let first = model.failed.first { Text("\(model.failed.count) didn't send. \(first)").foregroundStyle(.secondary) }
            case .stopped(let why):
                Image(systemName: "wifi.exclamationmark").font(.system(size: 56)).foregroundStyle(.orange)
                Text("\(model.sent) of \(model.count) sent").font(.title2.bold())
                Text(why).foregroundStyle(.secondary)
            default:
                Text(model.progress, format: .percent.precision(.fractionLength(0)))
                    .font(.system(size: 60, weight: .bold, design: .rounded)).monospacedDigit()
                ProgressView(value: model.progress)
                Text("\(model.sent) of \(model.count) sent to \(model.folder.folderName)").font(.headline)
                Text("Keep this open until it finishes.").foregroundStyle(.secondary)
            }
            Spacer()
            if model.stage == .done {
                Button { model.finish() } label: { Text("Done").frame(maxWidth: .infinity) }.mainAction()
            } else if case .stopped = model.stage {
                Button { model.start() } label: { Text("Try again").frame(maxWidth: .infinity) }.mainAction()
            }
        }
        .multilineTextAlignment(.center)
        .padding(24)
    }
}
