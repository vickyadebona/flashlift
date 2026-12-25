import Foundation
import ImageIO
import UniformTypeIdentifiers

/// One photo on an SD card. Nothing here ever writes to the card.
struct CardPhoto: Identifiable, Hashable, Sendable {
    let url: URL
    let date: Date?
    var id: URL { url }
    var name: String { url.lastPathComponent }
}

enum CardReader {
    struct Contents: Sendable {
        var photos: [CardPhoto] = []
        var unreadable = 0
    }

    /// The FZ55 only shoots JPEG. Files starting with a dot include the "._" copies a Mac leaves on cards.
    static func isPhoto(_ name: String) -> Bool {
        !name.hasPrefix(".") && UTType(filenameExtension: (name as NSString).pathExtension)?.conforms(to: .jpeg) == true
    }

    /// Picks out the Kodak photos, newest first.
    static func read(_ files: [URL]) -> Contents {
        var contents = Contents()
        for url in files where isPhoto(url.lastPathComponent) {
            autoreleasepool {
                // Only the start of the file is read, not the picture itself.
                let info = withAccess(to: url) { () -> [CFString: Any]? in
                    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
                    return CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
                }
                guard let info else { contents.unreadable += 1; return }
                if CameraMatch.isKodak(info) == true { contents.photos.append(CardPhoto(url: url, date: dateTaken(info))) }
            }
        }
        contents.photos.sort { ($0.date ?? .distantPast, $0.name) > ($1.date ?? .distantPast, $1.name) }
        return contents
    }

    /// iOS only lets the app open a file on a card between these two calls.
    static func withAccess<T>(to url: URL, _ job: () throws -> T) rethrows -> T {
        let started = url.startAccessingSecurityScopedResource()
        defer { if started { url.stopAccessingSecurityScopedResource() } }
        return try job()
    }

    static func thumbnail(_ url: URL, longSide: Int) -> CGImage? {
        withAccess(to: url) {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            return CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: longSide,
            ] as CFDictionary)
        }
    }

    /// Whether two photos are the same shot. Camera file names start over eventually, so the date has to
    /// agree too. A day's leeway allows for time zones, which the camera doesn't record.
    static func sameShot(_ a: Date?, _ b: Date?) -> Bool {
        guard let a, let b else { return false }
        return abs(a.timeIntervalSince(b)) < 26 * 3600
    }

    private static func dateTaken(_ info: [CFString: Any]) -> Date? {
        guard let text = (info[kCGImagePropertyExifDictionary] as? [CFString: Any])?[kCGImagePropertyExifDateTimeOriginal] as? String else { return nil }
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy:MM:dd HH:mm:ss"
        return format.date(from: text)
    }
}
