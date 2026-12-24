import Photos
import SwiftUI

struct UploadsView: View {
    @Environment(UploadEngine.self) private var engine
    @Environment(AppModel.self) private var model

    var body: some View {
        NavigationStack {
            Group {
                if engine.batches.isEmpty {
                    ContentUnavailableView {
                        Label("No uploads yet", systemImage: "arrow.up.circle")
                    } description: {
                        Text("Pick a folder on your PC, or another iPhone, and add some photos. Progress shows up here.")
                    } actions: {
                        Button("Choose a folder") { model.tab = .folders }.mainAction()
                    }
                } else {
                    ScrollView {
                        VStack(spacing: 14) {
                            if let current = engine.current {
                                CurrentUpload(batch: current)
                                ForEach(engine.batches.filter { !$0.isFinished && $0.id != current.id }) { QueuedBatch(batch: $0) }
                            }
                            ForEach(engine.batches.filter(\.isFinished).reversed()) { FinishedBatch(batch: $0) }
                        }
                        .padding(16)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Uploads")
        }
    }
}

private struct CurrentUpload: View {
    let batch: UploadBatch
    @Environment(UploadEngine.self) private var engine
    @Environment(PCConnection.self) private var connection
    @State private var confirmingCancel = false

    var body: some View {
        VStack(spacing: 14) {
            VStack(spacing: 18) {
                HStack(spacing: 12) {
                    BatchBadge(batch: batch)
                    VStack(alignment: .leading) {
                        Text(batch.title).font(.headline)
                        Text(status).font(.subheadline).foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                ring
                HStack {
                    figure("\(batch.done) of \(batch.count)", "sent")
                    figure(engine.sentBytes(batch).fileSize, "of \(batch.totalBytes.fileSize)")
                    figure(engine.speed > 50_000 ? "\(Int64(engine.speed).fileSize)/s" : "–", timeLeft)
                }
                HStack(spacing: 12) {
                    Button { engine.paused ? engine.resume() : engine.pause() } label: {
                        Label(engine.paused ? "Resume" : "Pause", systemImage: engine.paused ? "play.fill" : "pause.fill").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered).controlSize(.large).buttonBorderShape(.capsule)
                    Button("Cancel", role: .destructive) { confirmingCancel = true }
                        .buttonStyle(.bordered).controlSize(.large).buttonBorderShape(.capsule)
                }
            }
            .card()

            if let problem = engine.problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).card()
            }
            if !engine.active.isEmpty {
                VStack(spacing: 14) { ForEach(engine.active) { ActiveRow(upload: $0) } }.card()
            }
        }
        .confirmationDialog("Stop this upload?", isPresented: $confirmingCancel, titleVisibility: .visible) {
            Button("Stop upload", role: .destructive) { engine.remove(batch) }
            Button("Keep uploading", role: .cancel) {}
        } message: {
            Text("Files that already arrived stay there.")
        }
    }

    private var ring: some View {
        ZStack {
            Circle().stroke(.quaternary, lineWidth: 16)
            Circle()
                .trim(from: 0, to: engine.fraction(batch))
                .stroke(.tint, style: StrokeStyle(lineWidth: 16, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.smooth, value: engine.fraction(batch))
            Text(engine.fraction(batch), format: .percent.precision(.fractionLength(0)))
                .font(.system(size: 46, weight: .bold, design: .rounded)).monospacedDigit()
                .contentTransition(.numericText())
        }
        .frame(width: 190, height: 190)
        .padding(8)
        .accessibilityElement(children: .combine)
    }

    private var status: String {
        if engine.problem != nil { return "Stopped" }
        if engine.paused { return "Paused" }
        if let phone = batch.phone {
            return engine.isReachable(batch) ? "Sending to iPhone" : "Waiting. Open Receive on \(phone.name)."
        }
        if !connection.isConnected { return "Waiting for your PC" }
        return "Sending to your PC"
    }

    private var timeLeft: String {
        guard let seconds = engine.secondsLeft(batch) else { return "speed" }
        if seconds < 60 { return "under a minute left" }
        return Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated)) + " left"
    }

    private func figure(_ value: String, _ label: String) -> some View {
        VStack(spacing: 2) {
            Text(value).font(.subheadline.weight(.semibold)).monospacedDigit().minimumScaleFactor(0.8)
            Text(label).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .lineLimit(2)
        .frame(maxWidth: .infinity)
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
        if batch.phone == nil { FolderBadge(path: batch.folder) } else { PhoneBadge() }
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
                .labelStyle(.iconOnly).buttonStyle(.bordered).buttonBorderShape(.circle)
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

private struct Thumbnail: View {
    let assetID: String
    @State private var image: UIImage?

    var body: some View {
        Color(.tertiarySystemFill)
            .overlay { if let image { Image(uiImage: image).resizable().scaledToFill() } }
            .frame(width: 44, height: 44)
            .clipShape(.rect(cornerRadius: 10, style: .continuous))
            .accessibilityHidden(true)
            .task(id: assetID) {
                guard let asset = PhotoLibrary.asset(assetID) else { return }
                let options = PHImageRequestOptions()
                options.isNetworkAccessAllowed = false
                options.deliveryMode = .opportunistic
                PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: 132, height: 132), contentMode: .aspectFill, options: options) { found, _ in
                    if let found { image = found }
                }
            }
    }
}
