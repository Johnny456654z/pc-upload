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
            .navigationTitle("PC Upload")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: RemoteFolder.self) { FolderChooser(model: model, parent: $0) }
            .toolbar {
                if model.stage != .done {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel", systemImage: "xmark") { model.cancel() } }
                }
            }
        }
        .preferredColorScheme(.dark)
        .task {
            model.nearby.start()
            await model.connection.connect()
        }
    }
}

private struct FolderChooser: View {
    let model: ShareModel
    let parent: RemoteFolder?
    @State private var folders: [RemoteFolder]?
    @State private var problem: String?
    @State private var naming = false
    @State private var newName = ""
    @State private var connecting: Task<Void, Never>?

    var body: some View {
        Group {
            if let asking {
                AskingView(candidate: asking) { stopAsking() }
            } else if folders != nil || !phones.isEmpty {
                List {
                    if !phones.isEmpty {
                        Section("iPhones ready to receive") { ForEach(phones) { phoneRow($0) } }
                    }
                    if let folders { Section("^[\(model.count) item](inflect: true). Where should they go?") {
                        ForEach(folders) { row($0) }
                        Button("New folder", systemImage: "folder.badge.plus") { newName = ""; naming = true }
                    } }
                    if folders == nil, case .found(let candidates) = model.connection.state {
                        Section("Your PC") {
                            ForEach(candidates) { candidate in Button("Connect to \(candidate.peer.name)") { model.connection.ask(candidate) } }
                        }
                    }
                    if let problem { Text(problem).foregroundStyle(.orange) }
                }
            } else if case .found(let candidates) = model.connection.state {
                FoundPCs(connection: model.connection, candidates: candidates)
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
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .safeAreaInset(edge: .bottom) {
            if asking == nil, folders != nil || !phones.isEmpty {
                Button { model.start() } label: {
                    Text(nothingChosen ? "Choose where to send" : "Send to \(model.destination)").frame(maxWidth: .infinity)
                }
                .mainAction()
                .disabled(nothingChosen)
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

    private var phones: [PhoneTarget] { parent == nil ? model.nearby.phones : [] }
    private var nothingChosen: Bool { model.phone == nil && (model.folder.isEmpty || !model.connection.isConnected) }

    private var asking: Candidate? {
        if case .asking(let candidate) = model.connection.state { return candidate }
        return model.nearby.asking
    }

    private func stopAsking() {
        connecting?.cancel()
        if case .asking = model.connection.state { model.connection.stopAsking() }
    }

    private func choose(_ phone: PhoneTarget) {
        connecting?.cancel()
        problem = nil
        connecting = Task {
            do {
                try await model.nearby.connect(to: phone.id)
                model.phone = phone
            } catch { if !Task.isCancelled { problem = error.localizedDescription } }
        }
    }

    private func phoneRow(_ phone: PhoneTarget) -> some View {
        Button { choose(phone) } label: {
            HStack(spacing: 12) {
                SymbolTile(symbol: "iphone", size: 40)
                Text(phone.name).foregroundStyle(Color.primary)
                Spacer()
                if model.phone == phone { Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(.tint) }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(model.phone == phone ? .isSelected : [])
    }

    private func isChosen(_ folder: RemoteFolder) -> Bool { model.phone == nil && model.folder == folder.path }

    private func row(_ folder: RemoteFolder) -> some View {
        HStack(spacing: 12) {
            Button { model.folder = folder.path; model.phone = nil } label: {
                HStack(spacing: 12) {
                    SymbolTile(symbol: "folder.fill", size: 40)
                    Text(folder.name).foregroundStyle(Color.primary)
                    Spacer()
                    if isChosen(folder) { Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(.tint) }
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isChosen(folder) ? .isSelected : [])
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
                Text("\(model.sent) sent to \(model.destination)").font(.title2.bold())
                if let first = model.failed.first { Text("\(model.failed.count) didn't send. \(first)").foregroundStyle(.secondary) }
                if model.withoutText > 0 {
                    Text(PhotoDetails.canUseText ? "Added text (captions) couldn't be read for \(model.withoutText) of them. To include it, choose the photos inside the PC Upload app." : "Added text (captions) wasn't sent. This iPhone needs iOS 27 for that.")
                        .font(.subheadline).foregroundStyle(.orange)
                }
            case .stopped(let why):
                Image(systemName: "wifi.exclamationmark").font(.system(size: 56)).foregroundStyle(.orange)
                Text("\(model.sent) of \(model.count) sent").font(.title2.bold())
                Text(why).foregroundStyle(.secondary)
            default:
                Text(model.progress, format: .percent.precision(.fractionLength(0)))
                    .font(.system(size: 72, weight: .bold)).monospacedDigit()
                ProgressView(value: model.progress)
                Text("\(model.sent) of \(model.count) sent to \(model.destination)").font(.headline)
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
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
