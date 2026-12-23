import CoreGraphics
import Foundation
import ImageIO
import Photos
import UIKit
import UniformTypeIdentifiers

/// All reading from and writing to the Photos library.
enum PhotoLibrary {
    static let editFormat = "com.vickyadebona.flashlift"

    /// Newest additions last. "Added" order matters because camera clocks are often wrong.
    static func allPhotos() -> PHFetchResult<PHAsset> {
        let options = PHFetchOptions()
        options.predicate = NSPredicate(format: "mediaType == %d", PHAssetMediaType.image.rawValue)
        guard let recents = PHAssetCollection.fetchAssetCollections(with: .smartAlbum, subtype: .smartAlbumUserLibrary, options: nil).firstObject else {
            return PHAsset.fetchAssets(with: options)
        }
        return PHAsset.fetchAssets(in: recents, options: options)
    }

    /// nil means it couldn't be checked now, usually because the original is only in iCloud.
    static func isKodak(_ asset: PHAsset) async -> Bool? {
        guard !asset.mediaSubtypes.contains(.photoScreenshot) else { return false }
        guard let resource = PHAssetResource.assetResources(for: asset).first(where: { $0.type == .photo }) else { return nil }
        // The FZ55 only shoots JPEG, so iPhone HEIC photos can be skipped without opening them.
        guard UTType(resource.uniformTypeIdentifier)?.conforms(to: .jpeg) == true else { return false }
        return await HeaderReader().read(resource)
    }

    /// A small copy that Photos already keeps, which avoids opening (or downloading) the full-size original.
    static func thumbnail(_ asset: PHAsset, longSide: CGFloat) async throws -> CGImage {
        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = true
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .fast
        let image: UIImage = try await withCheckedThrowingContinuation { done in
            PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: longSide, height: longSide), contentMode: .aspectFit, options: options) { image, info in
                if let image { done.resume(returning: image) }
                else { done.resume(throwing: info?[PHImageErrorKey] as? Error ?? EngineError.unreadable) }
            }
        }
        if image.imageOrientation == .up, let cg = image.cgImage { return cg }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let upright = UIGraphicsImageRenderer(size: image.size, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: image.size)) }
        guard let cg = upright.cgImage else { throw EngineError.unreadable }
        return cg
    }

    static func preview(_ asset: PHAsset, longSide: Int) async throws -> CGImage {
        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = true
        options.deliveryMode = .highQualityFormat
        let data: Data = try await withCheckedThrowingContinuation { done in
            PHImageManager.default().requestImageDataAndOrientation(for: asset, options: options) { data, _, _, info in
                if let data { done.resume(returning: data) }
                else { done.resume(throwing: info?[PHImageErrorKey] as? Error ?? EngineError.unreadable) }
            }
        }
        let thumbnail: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: longSide,
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnail as CFDictionary) else { throw EngineError.unreadable }
        return image
    }

    struct PreparedEdit {
        let asset: PHAsset
        let output: PHContentEditingOutput
        let shareFile: URL
    }

    /// Renders one full-size edit. Nothing in the library changes until `commit`.
    static func prepare(_ asset: PHAsset, recipe: Recipe, shareFolder: URL) async throws -> PreparedEdit {
        let options = PHContentEditingInputRequestOptions()
        options.isNetworkAccessAllowed = true
        options.canHandleAdjustmentData = { $0.formatIdentifier == editFormat }
        let input: PHContentEditingInput = try await withCheckedThrowingContinuation { done in
            asset.requestContentEditingInput(with: options) { input, info in
                if let input { done.resume(returning: input) }
                else { done.resume(throwing: info[PHContentEditingInputErrorKey] as? Error ?? EngineError.unreadable) }
            }
        }
        guard let source = input.fullSizeImageURL else { throw EngineError.unreadable }
        let output = PHContentEditingOutput(contentEditingInput: input)
        output.adjustmentData = PHAdjustmentData(formatIdentifier: editFormat, formatVersion: "1", data: try JSONEncoder().encode(recipe))
        try await PhotoEngine.work { try PhotoEngine.writeEdited(from: source, to: output.renderedContentURL, recipe: recipe) }

        let name = PHAssetResource.assetResources(for: asset).first.map { ($0.originalFilename as NSString).deletingPathExtension } ?? "photo"
        let shareFile = shareFolder.appendingPathComponent("\(name)-\(UUID().uuidString.prefix(4)).jpg")
        try FileManager.default.copyItem(at: output.renderedContentURL, to: shareFile)
        return PreparedEdit(asset: asset, output: output, shareFile: shareFile)
    }

    /// One change request for the whole batch, so iOS asks for permission once. The
    /// originals stay in Photos: open a photo there and choose Edit > Revert.
    static func commit(_ edits: [PreparedEdit]) async throws {
        try await PHPhotoLibrary.shared().performChanges {
            for edit in edits { PHAssetChangeRequest(for: edit.asset).contentEditingOutput = edit.output }
        }
    }
}

/// Reads only the start of a file, where the camera name is stored.
private final class HeaderReader: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    private var finished = false
    private var request: PHAssetResourceDataRequestID?

    func read(_ resource: PHAssetResource) async -> Bool? {
        await withCheckedContinuation { (done: CheckedContinuation<Bool?, Never>) in
            let options = PHAssetResourceRequestOptions()
            options.isNetworkAccessAllowed = false
            let id = PHAssetResourceManager.default().requestData(for: resource, options: options) { [self] chunk in
                lock.lock(); defer { lock.unlock() }
                guard !finished else { return }
                data.append(chunk)
                var answer = CameraMatch.isKodak(data, complete: false)
                if answer == nil, data.count > 512 * 1024 { answer = false }
                guard let answer else { return }
                finished = true
                done.resume(returning: answer)
                if let request { PHAssetResourceManager.default().cancelDataRequest(request) }
            } completionHandler: { [self] error in
                lock.lock(); defer { lock.unlock() }
                guard !finished else { return }
                finished = true
                done.resume(returning: error == nil ? CameraMatch.isKodak(data, complete: true) : nil)
            }
            lock.lock()
            request = id
            let alreadyDone = finished
            lock.unlock()
            if alreadyDone { PHAssetResourceManager.default().cancelDataRequest(id) }
        }
    }
}
