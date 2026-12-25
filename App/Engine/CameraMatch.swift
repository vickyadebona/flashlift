import Foundation
import ImageIO

enum CameraMatch {
    /// True or false once the camera name is known, nil if `data` doesn't hold it yet.
    static func isKodak(_ data: Data, complete: Bool) -> Bool? {
        let source = CGImageSourceCreateIncremental(nil)
        CGImageSourceUpdateData(source, data as CFData, complete)
        guard let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return complete ? false : nil }
        return isKodak(info) ?? (complete ? false : nil)
    }

    /// nil if the details don't name a camera.
    static func isKodak(_ info: [CFString: Any]) -> Bool? {
        let tiff = info[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        guard let make = tiff?[kCGImagePropertyTIFFMake] as? String else { return nil }
        let camera = (make + " " + (tiff?[kCGImagePropertyTIFFModel] as? String ?? "")).lowercased()
        // Kodak PIXPRO cameras are made by JK Imaging.
        return ["kodak", "pixpro", "jk imaging", "fz55"].contains { camera.contains($0) }
    }
}
