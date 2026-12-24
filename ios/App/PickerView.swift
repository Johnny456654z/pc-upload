import Photos
import PhotosUI
import SwiftUI

@MainActor @Observable
final class PickerModel {
    enum Filter: String, CaseIterable, Identifiable {
        case all = "All", new = "Not sent", photos = "Photos", videos = "Videos"
        var id: Self { self }
    }
    struct Album: Identifiable, Hashable {
        let id: String
        let title: String
        let collection: PHAssetCollection
    }

    private(set) var assets: [PHAsset] = []
    private(set) var albums: [Album] = []
    private(set) var contentVersion = 0
    private(set) var selectionVersion = 0
    private(set) var selected: [String: PHAsset] = [:]
    private(set) var selectedBytes: Int64?
    private(set) var isLoaded = false
    var filter = Filter.all
    var album: Album?

    @ObservationIgnored private let sent: Set<String>
    @ObservationIgnored private var sizing: Task<Void, Never>?

    init(sent: Set<String>) { self.sent = sent }

    func wasSent(_ asset: PHAsset) -> Bool { sent.contains(asset.localIdentifier) }
    func isSelected(_ asset: PHAsset) -> Bool { selected[asset.localIdentifier] != nil }
    var allSelected: Bool { !assets.isEmpty && assets.allSatisfy(isSelected) }

    func set(_ asset: PHAsset, selected on: Bool) {
        selected[asset.localIdentifier] = on ? asset : nil
        measure()
    }

    func toggleAll() {
        if allSelected {
            for asset in assets { selected[asset.localIdentifier] = nil }
        } else {
            for asset in assets { selected[asset.localIdentifier] = asset }
        }
        selectionVersion += 1
        measure()
    }

    func load() async {
        let filter = filter, collection = album?.collection, sent = sent
        let found = await Task.detached(priority: .userInitiated) { () -> [PHAsset] in
            let options = PHFetchOptions()
            options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
            switch filter {
            case .photos: options.predicate = NSPredicate(format: "mediaType == %d", PHAssetMediaType.image.rawValue)
            case .videos: options.predicate = NSPredicate(format: "mediaType == %d", PHAssetMediaType.video.rawValue)
            default: options.predicate = NSPredicate(format: "mediaType == %d || mediaType == %d", PHAssetMediaType.image.rawValue, PHAssetMediaType.video.rawValue)
            }
            let result = collection.map { PHAsset.fetchAssets(in: $0, options: options) } ?? PHAsset.fetchAssets(with: options)
            let all = result.objects(at: IndexSet(integersIn: 0..<result.count))
            return filter == .new ? all.filter { !sent.contains($0.localIdentifier) } : all
        }.value
        guard !Task.isCancelled else { return }
        assets = found
        contentVersion += 1
        isLoaded = true
        if albums.isEmpty { albums = await Self.findAlbums() }
    }

    private static func findAlbums() async -> [Album] {
        await Task.detached {
            var albums: [Album] = []
            let smart: [PHAssetCollectionSubtype] = [.smartAlbumFavorites, .smartAlbumScreenshots, .smartAlbumSelfPortraits, .smartAlbumPanoramas, .smartAlbumSlomoVideos]
            var results = smart.map { PHAssetCollection.fetchAssetCollections(with: .smartAlbum, subtype: $0, options: nil) }
            results.append(PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: nil))
            for result in results {
                result.enumerateObjects { collection, _, _ in
                    guard let title = collection.localizedTitle, PHAsset.fetchAssets(in: collection, options: nil).count > 0 else { return }
                    albums.append(Album(id: collection.localIdentifier, title: title, collection: collection))
                }
            }
            return albums
        }.value
    }

    private func measure() {
        sizing?.cancel()
        selectedBytes = nil
        guard !selected.isEmpty else { return }
        sizing = Task {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            let bytes = await SizeIndex.shared.total(Array(selected.values))
            if !Task.isCancelled { selectedBytes = bytes }
        }
    }

    /// Oldest first, so they arrive in the order they were taken.
    var chosen: [PHAsset] {
        selected.values.sorted { ($0.creationDate ?? .distantPast) < ($1.creationDate ?? .distantPast) }
    }
}

struct PickerView: View {
    let target: PickTarget
    @Environment(AppModel.self) private var app
    @Environment(UploadEngine.self) private var engine
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var access = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    @State private var model: PickerModel?
    @State private var starting = false

    var body: some View {
        NavigationStack {
            Group {
                if access == .denied || access == .restricted {
                    noAccess
                } else if let model {
                    picker(model)
                } else {
                    ProgressView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle(target.title)
            .barSubtitle(subtitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", systemImage: "xmark") { dismiss() } }
                if let model, !model.assets.isEmpty {
                    ToolbarItem(placement: .primaryAction) {
                        Button(model.allSelected ? "Clear All" : "Select All") { model.toggleAll() }
                            .accessibilityIdentifier("selectAll")
                    }
                }
            }
        }
        .task {
            if access == .notDetermined { access = await PHPhotoLibrary.requestAuthorization(for: .readWrite) }
            if access == .authorized || access == .limited { model = PickerModel(sent: target.phone == nil ? Set(engine.sent.keys) : []) }
        }
    }

    private var subtitle: String {
        guard let model else { return "" }
        guard !model.selected.isEmpty else { return model.album?.title ?? "" }
        return "\(model.selected.count) selected" + (model.selectedBytes.map { ", \($0.fileSize)" } ?? "")
    }

    private func picker(_ model: PickerModel) -> some View {
        ZStack {
            // The photos run edge to edge, under the glass.
            PhotoGrid(model: model, contentVersion: model.contentVersion, selectionVersion: model.selectionVersion)
                .ignoresSafeArea()
            if model.isLoaded && model.assets.isEmpty {
                ContentUnavailableView(
                    model.filter == .new ? "Everything here is sent" : "Nothing here",
                    systemImage: model.filter == .new ? "checkmark.circle" : "photo.on.rectangle")
            }
        }
        .solidBarBeforeGlass()
        .safeAreaInset(edge: .bottom) { bottomBar(model) }
        .task(id: "\(model.filter.rawValue)-\(model.album?.id ?? "")") { await model.load() }
    }

    private func bottomBar(_ model: PickerModel) -> some View {
        VStack(spacing: 10) {
            if access == .limited {
                Button("Only some photos are shared. Allow all") { openURL(URL(string: UIApplication.openSettingsURLString)!) }
                    .font(.subheadline).quietAction()
            }
            if !PhotoDetails.canUseText {
                Text("Added text (captions) won't be sent. This iPhone needs iOS 27 for that.")
                    .font(.footnote).foregroundStyle(.orange).multilineTextAlignment(.center)
            }
            HStack(spacing: 10) {
                filters(model)
                Button { start(model) } label: {
                    Group {
                        if starting { ProgressView() } else {
                            Text(model.selected.isEmpty ? "Select Photos" : "Send \(model.selected.count)").fontWeight(.semibold).monospacedDigit()
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
                .mainAction()
                .disabled(model.selected.isEmpty || starting)
                .accessibilityIdentifier("upload")
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 10)
    }

    private func filters(_ model: PickerModel) -> some View {
        @Bindable var model = model
        let filtering = model.filter != .all || model.album != nil
        return Menu {
            Picker("Show", selection: $model.filter) {
                ForEach(PickerModel.Filter.allCases.filter { target.phone == nil || $0 != .new }) { Text($0.rawValue).tag($0) }
            }
            Picker("Album", selection: $model.album) {
                Text("Whole library").tag(PickerModel.Album?.none)
                ForEach(model.albums) { Text($0.title).tag(PickerModel.Album?.some($0)) }
            }
            .pickerStyle(.menu)
        } label: {
            Image(systemName: filtering ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease")
        }
        .quietAction()
        .buttonBorderShape(.circle)
        .accessibilityLabel("Filter")
        .accessibilityValue([model.filter.rawValue, model.album?.title].compactMap { $0 }.joined(separator: ", "))
    }

    private var noAccess: some View {
        ContentUnavailableView {
            Label("Photo access is off", systemImage: "photo.badge.exclamationmark")
        } description: {
            Text("Allow full access to Photos so you can choose what to send.")
        } actions: {
            Button("Open iPhone Settings") { openURL(URL(string: UIApplication.openSettingsURLString)!) }.mainAction()
        }
    }

    private func start(_ model: PickerModel) {
        starting = true
        Task {
            await engine.add(model.chosen, to: target.path, phone: target.phone)
            app.tab = .uploads
            dismiss()
        }
    }
}
