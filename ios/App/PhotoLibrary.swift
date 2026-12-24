import Foundation
import Photos

/// One file to write out. A single photo can be several: the original, its Live Photo clip, an edited copy.
struct ExportPiece {
    let resource: PHAssetResource
    let name: String
}

struct ExportPlan {
    var pieces: [ExportPiece]
    /// False when settings leave something out, in which case the photo is never offered for deletion.
    var isComplete: Bool
}

enum PhotoLibrary {
    static func asset(_ id: String) -> PHAsset? {
        PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject
    }

    static func plan(for asset: PHAsset, livePhotos: Bool, edits: Bool) -> ExportPlan {
        let all = PHAssetResource.assetResources(for: asset)
        let main = all.first { $0.type == .photo || $0.type == .video || $0.type == .audio }
        let base = ((main ?? all.first)?.originalFilename as NSString?)?.deletingPathExtension ?? "Photo"
        var plan = ExportPlan(pieces: [], isComplete: true)

        func add(_ resource: PHAssetResource, suffix: String = "", when wanted: Bool = true) {
            guard wanted else { plan.isComplete = false; return }
            let ext = (resource.originalFilename as NSString).pathExtension
            plan.pieces.append(ExportPiece(resource: resource, name: base + suffix + (ext.isEmpty ? "" : ".\(ext)")))
        }
        for resource in all {
            switch resource.type {
            case .photo, .video, .audio, .alternatePhoto: add(resource)
            case .pairedVideo: add(resource, when: livePhotos)
            case .fullSizePhoto, .fullSizeVideo: add(resource, suffix: " (edited)", when: edits || main == nil)
            case .fullSizePairedVideo: add(resource, suffix: " (edited)", when: livePhotos && edits)
            default: break
            }
        }
        return plan
    }

    static func size(of resource: PHAssetResource) -> Int64 {
        guard resource.responds(to: NSSelectorFromString("fileSize")) else { return 0 }
        return (resource.value(forKey: "fileSize") as? NSNumber)?.int64Value ?? 0
    }

    static func export(_ resource: PHAssetResource, to url: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = true // Fetches the original if it only lives in iCloud.
        options.progressHandler = progress
        try await PHAssetResourceManager.default().writeData(for: resource, toFile: url, options: options)
    }
}

/// Remembers how big each photo is, because looking it up is slow for thousands of them.
actor SizeIndex {
    static let shared = SizeIndex()
    private var known: [String: Int64] = [:]

    func size(of asset: PHAsset) -> Int64 {
        if let size = known[asset.localIdentifier] { return size }
        let plan = PhotoLibrary.plan(for: asset, livePhotos: UploadOptions.livePhotos, edits: UploadOptions.edits)
        let size = plan.pieces.reduce(Int64(0)) { $0 + PhotoLibrary.size(of: $1.resource) }
        known[asset.localIdentifier] = size
        return size
    }

    func total(_ assets: [PHAsset]) -> Int64? {
        var sum: Int64 = 0
        for asset in assets {
            if Task.isCancelled { return nil }
            sum += autoreleasepool { size(of: asset) }
        }
        return sum
    }

    func forget() { known = [:] }
}

enum UploadOptions {
    static var livePhotos: Bool { UserDefaults.standard.object(forKey: "livePhotos") as? Bool ?? true }
    static var edits: Bool { UserDefaults.standard.object(forKey: "edits") as? Bool ?? true }
    static var keepAwake: Bool { UserDefaults.standard.object(forKey: "keepAwake") as? Bool ?? true }
}
