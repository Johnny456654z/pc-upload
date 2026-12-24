import Photos
import SwiftUI

struct UploadsView: View {
    @Environment(UploadEngine.self) private var engine
    @Environment(AppModel.self) private var model

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    if let current = engine.current {
                        CurrentUpload(batch: current)
                        ForEach(engine.batches.filter { !$0.isFinished && $0.id != current.id }) { QueuedBatch(batch: $0) }
                    } else {
                        LiveChrome(place: .uploads, drops: arrived, photo: lastSent).frame(height: 380).padding(.horizontal, -16)
                        if let last = engine.batches.last {
                            ScreenTitle(title: last.failed == 0 ? "All sent" : "\(last.done) of \(last.count) sent", detail: "To \(last.title)")
                                .padding(.bottom, 14)
                        } else {
                            ScreenTitle(title: "No uploads yet", detail: "Pick a folder on your PC, or another iPhone, and add some photos.")
                            Button("Choose a folder") { model.tab = .folders }.mainAction().padding(.top, 14)
                        }
                    }
                    ForEach(engine.batches.filter(\.isFinished).reversed()) { FinishedBatch(batch: $0) }
                }
                .padding(.horizontal, 16).padding(.bottom, 20)
            }
            .mainScreen(title: "Uploads")
        }
    }

    private var arrived: Int { engine.batches.reduce(0) { $0 + $1.done } }
    private var lastSent: String? { engine.batches.last?.items.last { $0.state == .done }?.assetID }
}

private struct CurrentUpload: View {
    let batch: UploadBatch
    @Environment(UploadEngine.self) private var engine
    @Environment(PCConnection.self) private var connection
    @State private var confirmingCancel = false

    var body: some View {
        VStack(spacing: 14) {
            VStack(spacing: 0) {
                Text(batch.title).font(.title3.bold()).lineLimit(1).padding(.top, 14)
                LiveChrome(place: .uploads, busy: engine.isWorking, drops: batch.done, photo: photo).frame(height: 380).padding(.horizontal, -16)
                Text(engine.fraction(batch), format: .percent.precision(.fractionLength(0)))
                    .font(.system(size: 84, weight: .bold)).monospacedDigit().tracking(-4)
                    .lineLimit(1).minimumScaleFactor(0.6)
                    .contentTransition(.numericText())
                    .animation(.smooth, value: engine.fraction(batch))
                    .accessibilityIdentifier("percent")
                Text(status).foregroundStyle(Theme.quiet).multilineTextAlignment(.center).padding(.top, 6)
                HStack(spacing: 12) {
                    Button(engine.paused ? "Resume" : "Pause") { engine.paused ? engine.resume() : engine.pause() }.quietAction()
                    Button("Cancel") { confirmingCancel = true }.quietAction()
                }
                .padding(.top, 22)
            }
            .padding(.bottom, 14)

            if let problem = engine.problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).card()
            }
            if !engine.active.isEmpty {
                VStack(spacing: 14) {
                    HStack {
                        Text("\(engine.sentBytes(batch).fileSize) of \(batch.totalBytes.fileSize)")
                        Spacer()
                        if engine.speed > 50_000 { Text("\(Int64(engine.speed).fileSize)/s") }
                    }
                    .font(.caption).foregroundStyle(Theme.quiet).monospacedDigit()
                    ForEach(engine.active) { ActiveRow(upload: $0) }
                }
                .card()
            }
        }
        .confirmationDialog("Stop this upload?", isPresented: $confirmingCancel, titleVisibility: .visible) {
            Button("Stop upload", role: .destructive) { engine.remove(batch) }
            Button("Keep uploading", role: .cancel) {}
        } message: {
            Text("Files that already arrived stay there.")
        }
    }

    /// The photo on its way right now gives the metal its colours.
    private var photo: String? {
        let mine = engine.active.filter { $0.batch == batch.id }
        return (mine.first { $0.phase == .sending } ?? mine.first)?.assetID ?? batch.items.last { $0.state == .done }?.assetID
    }

    private var status: String {
        let count = "\(batch.done) of \(batch.count) sent"
        if engine.problem != nil { return "\(count), stopped" }
        if engine.paused { return "\(count), paused" }
        if let phone = batch.phone, !engine.isReachable(batch) { return "Waiting. Open Receive on \(phone.name)." }
        if batch.phone == nil, !connection.isConnected { return "\(count), waiting for your PC" }
        guard let seconds = engine.secondsLeft(batch) else { return count }
        if seconds < 60 { return "\(count), under a minute left" }
        return "\(count), about " + Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated)) + " left"
    }
}

private struct ActiveRow: View {
    let upload: ActiveUpload

    var body: some View {
        HStack(spacing: 12) {
            Thumbnail(assetID: upload.assetID)
            VStack(alignment: .leading, spacing: 6) {
                Text(upload.name.isEmpty ? "Preparing" : upload.name).font(.subheadline.weight(.medium)).lineLimit(1).truncationMode(.middle)
                if upload.phase == .preparing {
                    Text("Getting the original").font(.caption).foregroundStyle(.secondary)
                } else {
                    ProgressView(value: upload.sent)
                }
            }
            Text(upload.size.fileSize).font(.caption).foregroundStyle(.secondary).monospacedDigit()
        }
    }
}

private struct BatchBadge: View {
    let batch: UploadBatch
    var body: some View {
        if batch.phone == nil { FolderPicture(path: batch.folder) } else { SymbolTile(symbol: "iphone") }
    }
}

private struct QueuedBatch: View {
    let batch: UploadBatch
    @Environment(UploadEngine.self) private var engine

    var body: some View {
        HStack(spacing: 12) {
            BatchBadge(batch: batch)
            VStack(alignment: .leading) {
                Text(batch.title).font(.headline)
                Text("Up next: \(batch.count), \(batch.totalBytes.fileSize)").font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Remove", systemImage: "xmark") { engine.remove(batch) }
                .labelStyle(.iconOnly).buttonStyle(.bordered).buttonBorderShape(.circle).tint(.white)
        }
        .card()
    }
}

private struct FinishedBatch: View {
    let batch: UploadBatch
    @Environment(UploadEngine.self) private var engine
    @State private var canDelete: [PHAsset] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                BatchBadge(batch: batch)
                VStack(alignment: .leading) {
                    Text(batch.title).font(.headline)
                    Text("\(batch.done) sent, \(batch.totalBytes.fileSize)").font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: batch.failed == 0 ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                    .font(.title2).foregroundStyle(batch.failed == 0 ? AnyShapeStyle(.tint) : AnyShapeStyle(.orange))
                    .accessibilityLabel(batch.failed == 0 ? "All sent and checked" : "Some didn't send")
                    .accessibilityIdentifier("batchDone")
            }
            if batch.failed > 0 {
                VStack(alignment: .leading, spacing: 8) {
                    Text("\(batch.failed) didn't send. \(batch.firstError ?? "")").font(.subheadline)
                    Button("Try those again") { engine.retryFailed(batch) }.buttonStyle(.bordered).buttonBorderShape(.capsule)
                }
            }
            if !canDelete.isEmpty {
                Divider()
                Button { deleteFromPhone() } label: {
                    Label("Free up space on iPhone", systemImage: "trash").font(.subheadline.weight(.medium))
                }
                Text("Moves \(canDelete.count) checked items to Recently Deleted. Your iPhone asks first.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .card()
        .contextMenu { Button("Remove from list", systemImage: "xmark") { engine.remove(batch) } }
        .task(id: batch.done) { canDelete = engine.deletable(batch) }
    }

    private func deleteFromPhone() {
        // Looked up again so nothing edited in the meantime is included.
        let assets = engine.deletable(batch)
        Task {
            try? await PHPhotoLibrary.shared().performChanges { PHAssetChangeRequest.deleteAssets(assets as NSArray) }
            canDelete = engine.deletable(batch)
        }
    }
}

struct Thumbnail: View {
    let assetID: String
    var size: CGFloat = 44
    var placeholder = Color(.tertiarySystemFill)
    @State private var image: UIImage?

    var body: some View {
        placeholder
            .overlay { if let image { Image(uiImage: image).resizable().scaledToFill() } }
            .frame(width: size, height: size)
            .clipShape(.rect(cornerRadius: size * 0.29, style: .continuous))
            .accessibilityHidden(true)
            .task(id: assetID) {
                guard let asset = PhotoLibrary.asset(assetID) else { return }
                let options = PHImageRequestOptions()
                options.isNetworkAccessAllowed = false
                options.deliveryMode = .opportunistic
                PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: size * 3, height: size * 3), contentMode: .aspectFill, options: options) { found, _ in
                    if let found { image = found }
                }
            }
    }
}
