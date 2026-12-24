import AVFoundation
import CoreLocation
import Foundation
import ImageIO
import Photos

/// What the Photos app knows about a photo that isn't inside the photo file itself,
/// such as a caption somebody added.
struct PhotoDetails: Codable {
    var caption: String?
    var keywords: [String]?
    /// One to five stars.
    var rating: Int?
    var favorite: Bool?
    var albums: [String]?
    var takenMs: Int64?
    var latitude: Double?
    var longitude: Double?
    var altitude: Double?
    /// The place in Photos differs from the one in the file, because it was added or moved by hand.
    var placeChanged: Bool?

    init(_ asset: PHAsset) {
        if #available(iOS 27, *) {
            let more = asset.extendedMetadata
            caption = more.caption.flatMap { $0.isEmpty ? nil : String($0.prefix(8000)) }
            keywords = more.keywords.isEmpty ? nil : more.keywords.prefix(200).map { String($0.prefix(100)) }
            rating = Self.stars.firstIndex(of: asset.rating).flatMap { $0 > 0 ? $0 : nil }
        }
        favorite = asset.isFavorite ? true : nil
        takenMs = asset.creationDate.map { Int64($0.timeIntervalSince1970 * 1000) }
        if let place = asset.location, CLLocationCoordinate2DIsValid(place.coordinate) {
            latitude = place.coordinate.latitude
            longitude = place.coordinate.longitude
            altitude = place.verticalAccuracy > 0 ? place.altitude : nil
        }
        var names: [String] = []
        PHAssetCollection.fetchAssetCollectionsContaining(asset, with: .album, options: nil).enumerateObjects { album, _, _ in
            if let name = album.localizedTitle, names.count < 100 { names.append(String(name.prefix(200))) }
        }
        albums = names.isEmpty ? nil : names.sorted()
    }

    /// Compares with the place inside the file that is about to be sent.
    mutating func compare(with file: URL) async {
        guard let latitude, let longitude else { return }
        let here = CLLocation(latitude: latitude, longitude: longitude)
        guard let inside = await Self.place(in: file) else { placeChanged = true; return }
        if inside.distance(from: here) > 50 { placeChanged = true }
    }

    private static func place(in file: URL) async -> CLLocation? {
        if let source = CGImageSourceCreateWithURL(file as CFURL, nil), CGImageSourceGetCount(source) > 0 {
            guard let all = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let gps = all[kCGImagePropertyGPSDictionary] as? [CFString: Any],
                  let latitude = gps[kCGImagePropertyGPSLatitude] as? Double, let longitude = gps[kCGImagePropertyGPSLongitude] as? Double else { return nil }
            return CLLocation(latitude: gps[kCGImagePropertyGPSLatitudeRef] as? String == "S" ? -latitude : latitude,
                              longitude: gps[kCGImagePropertyGPSLongitudeRef] as? String == "W" ? -longitude : longitude)
        }
        guard let items = try? await AVURLAsset(url: file).load(.metadata),
              let item = AVMetadataItem.metadataItems(from: items, filteredByIdentifier: .quickTimeMetadataLocationISO6709).first,
              let text = try? await item.load(.stringValue) else { return nil }
        // Looks like +32.0853+034.7818+012.000/
        let numbers = text.matches(of: #/[+-][0-9.]+/#).compactMap { Double($0.output) }
        return numbers.count >= 2 ? CLLocation(latitude: numbers[0], longitude: numbers[1]) : nil
    }

    // MARK: Putting them back

    /// Call inside a Photos change block.
    func apply(to request: PHAssetChangeRequest) {
        if favorite == true { request.isFavorite = true }
        if let latitude, let longitude {
            let point = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
            if CLLocationCoordinate2DIsValid(point) {
                request.location = CLLocation(coordinate: point, altitude: altitude ?? 0, horizontalAccuracy: 0,
                                              verticalAccuracy: altitude == nil ? -1 : 0, timestamp: request.creationDate ?? .now)
            }
        }
        if #available(iOS 27, *) {
            if let caption { request.caption = caption }
            for word in keywords ?? [] { request.addKeyword(word) }
            if let rating, Self.stars.indices.contains(rating) { request.rating = Self.stars[rating] }
        }
    }

    @available(iOS 27, *)
    private static var stars: [PHAsset.Rating] { [.unset, .one, .two, .three, .four, .five] }

    // MARK: Sharing from Photos

    /// The share menu hands over only a file. Finds the photo it came from by name and time,
    /// and gives nothing unless exactly one fits.
    static func find(name: String, taken: Date?) -> PhotoDetails? {
        guard let taken, [.authorized, .limited].contains(PHPhotoLibrary.authorizationStatus(for: .readWrite)) else { return nil }
        let options = PHFetchOptions()
        options.predicate = NSPredicate(format: "creationDate >= %@ AND creationDate <= %@",
                                        taken.addingTimeInterval(-2) as NSDate, taken.addingTimeInterval(2) as NSDate)
        options.fetchLimit = 60
        let base = (name as NSString).deletingPathExtension.lowercased()
        var found: [PHAsset] = []
        PHAsset.fetchAssets(with: options).enumerateObjects { asset, _, _ in
            let names = PHAssetResource.assetResources(for: asset).map { ($0.originalFilename as NSString).deletingPathExtension.lowercased() }
            if names.contains(base) { found.append(asset) }
        }
        return found.count == 1 ? PhotoDetails(found[0]) : nil
    }
}
