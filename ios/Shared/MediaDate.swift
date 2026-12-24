import AVFoundation
import Foundation
import ImageIO

enum MediaDate {
    /// When a photo or video was taken, read from the file itself.
    static func taken(_ file: URL) async -> Date? {
        if let source = CGImageSourceCreateWithURL(file as CFURL, nil),
           let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any],
           let text = exif[kCGImagePropertyExifDateTimeOriginal] as? String {
            let format = DateFormatter()
            format.locale = Locale(identifier: "en_US_POSIX")
            format.dateFormat = "yyyy:MM:dd HH:mm:ss"
            // Without this, a photo taken in another time zone would get the wrong time.
            if let zone = exif[kCGImagePropertyExifOffsetTimeOriginal] as? String {
                format.dateFormat = "yyyy:MM:dd HH:mm:ssxxx"
                if let date = format.date(from: text + zone) { return date }
                format.dateFormat = "yyyy:MM:dd HH:mm:ss"
            }
            return format.date(from: text)
        }
        guard let item = try? await AVURLAsset(url: file).load(.creationDate) else { return nil }
        return try? await item.load(.dateValue)
    }
}
