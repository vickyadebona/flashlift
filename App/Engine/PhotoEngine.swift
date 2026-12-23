import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Vision

enum EngineError: LocalizedError {
    case unreadable, renderFailed
    var errorDescription: String? {
        switch self {
        case .unreadable: "This photo couldn't be read."
        case .renderFailed: "This photo couldn't be edited."
        }
    }
}

/// Everything here runs on the device. Photos are never uploaded.
enum PhotoEngine {
    static let context = CIContext(options: [.cacheIntermediates: false])
    static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

    /// Two at a time. Vision and Core Image block their thread while they wait for helpers, so
    /// running them on Swift's shared threads can leave none free and freeze every photo.
    private static let workers: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 2
        queue.qualityOfService = .userInitiated
        return queue
    }()

    /// Use this for all analysis and rendering in the app.
    static func work<T>(_ job: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { done in
            workers.addOperation { done.resume(with: Result { try autoreleasepool { try job() } }) }
        }
    }

    static func load(_ url: URL) throws -> CIImage {
        guard let image = CIImage(contentsOf: url, options: [.applyOrientationProperty: true]) else { throw EngineError.unreadable }
        return image.transformed(by: .init(translationX: -image.extent.minX, y: -image.extent.minY))
    }

    static func analyze(_ image: CIImage) throws -> PhotoStats {
        let small = resized(image, longSide: 320)
        let w = Int(small.extent.width), h = Int(small.extent.height)
        guard w > 0, h > 0 else { throw EngineError.unreadable }
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        context.render(small, toBitmap: &pixels, rowBytes: w * 4,
                       bounds: CGRect(x: 0, y: 0, width: w, height: h), format: .RGBA8, colorSpace: sRGB)

        var luma = [Double](repeating: 0, count: w * h)
        var weighted = 0.0, weights = 0.0
        for y in 0..<h {
            for x in 0..<w {
                let i = (y * w + x) * 4
                let v = Recipe.luma(SIMD3(Double(pixels[i]), Double(pixels[i + 1]), Double(pixels[i + 2])) / 255)
                luma[y * w + x] = v
                // The subject is usually near the middle.
                let dx = (Double(x) / Double(w) - 0.5) * 2, dy = (Double(y) / Double(h) - 0.5) * 2
                let weight = 1 - 0.35 * (dx * dx + dy * dy)
                weighted += v * weight; weights += weight
            }
        }

        let sorted = luma.sorted()
        return PhotoStats(
            mean: weighted / weights,
            highlights: sorted[min(sorted.count - 1, sorted.count * 95 / 100)],
            darkShare: Double(sorted.prefix { $0 < 0.12 }.count) / Double(sorted.count),
            faces: faceBoxes(image).compactMap { median(luma, w, h, in: $0) }
        )
    }

    static func render(_ original: CIImage, recipe: Recipe) -> CIImage {
        let image = recipe.shadowGain > 1.05 ? withoutColorSpeckle(original) : original
        let base = toned(image, recipe)
        guard recipe.shadowGain > recipe.gain + 0.01 else { return base }
        var strong = recipe
        strong.gain = recipe.shadowGain
        let blend = CIFilter.blendWithMask()
        blend.inputImage = toned(image, strong)
        blend.backgroundImage = base
        blend.maskImage = shadowMask(image)
        return blend.outputImage?.cropped(to: image.extent) ?? base
    }

    /// Evens out color, but not brightness, in dark areas, so lifting them doesn't bring up
    /// red and green speckle. Detail and natural grain live in the brightness and stay.
    private static func withoutColorSpeckle(_ image: CIImage) -> CIImage {
        let radius = max(image.extent.width, image.extent.height) / 650
        guard radius >= 1 else { return image }
        let color = CIFilter.colorBlendMode()
        color.inputImage = image.clampedToExtent().applyingGaussianBlur(sigma: radius).cropped(to: image.extent)
        color.backgroundImage = image
        let blend = CIFilter.blendWithMask()
        blend.inputImage = color.outputImage
        blend.backgroundImage = image
        blend.maskImage = shadowMask(image)
        return blend.outputImage?.cropped(to: image.extent) ?? image
    }

    /// White in dark areas, black in bright ones. Smoothed so texture survives, but following
    /// edges so there's no glow around people. Made at one fixed size, so the preview matches the saved photo.
    private static func shadowMask(_ image: CIImage) -> CIImage {
        let small = resized(image, longSide: 480)
        let gray = CIFilter.maximumComponent()
        gray.inputImage = small
        // The filter takes a tiny image and sharpens it back up along the guide's edges.
        // It returns nothing if either image is unbounded, so both are cropped.
        let level = gray.outputImage!.cropped(to: small.extent)
        let smooth = resized(level, longSide: 60).applyingFilter("CIGuidedFilter", parameters: [
            "inputGuideImage": level, "inputRadius": 3, "inputEpsilon": 0.001,
        ]).cropped(to: small.extent)
        let ramp = CIFilter.colorCubeWithColorSpace()
        ramp.inputImage = smooth
        ramp.cubeDimension = Float(rampSize)
        ramp.cubeData = rampCube
        // The mask filter reads linear values, so the ramp must be written without gamma.
        ramp.colorSpace = sRGB
        let linear = ramp.outputImage!.applyingFilter("CILinearToSRGBToneCurve")
        return linear.clampedToExtent()
            .transformed(by: .init(scaleX: image.extent.width / small.extent.width, y: image.extent.height / small.extent.height))
            .cropped(to: image.extent)
    }

    private static let rampSize = 32
    /// Full lift up to 0.15, none from 0.6.
    private static let rampCube: Data = {
        let n = rampSize
        var cube = [Float]()
        for b in 0..<n { for g in 0..<n { for r in 0..<n {
            let t = min(max((0.6 - Double(max(r, g, b)) / Double(n - 1)) / 0.45, 0), 1)
            let w = Float(t * t * (3 - 2 * t))
            cube += [w, w, w, 1]
        } } }
        return cube.withUnsafeBufferPointer { Data(buffer: $0) }
    }()

    private static func toned(_ image: CIImage, _ recipe: Recipe) -> CIImage {
        let n = 48
        var cube = [Float]()
        cube.reserveCapacity(n * n * n * 4)
        let step = 1 / Double(n - 1)
        for b in 0..<n { for g in 0..<n { for r in 0..<n {
            let c = recipe.apply(SIMD3(Double(r), Double(g), Double(b)) * step)
            cube.append(Float(c.x)); cube.append(Float(c.y)); cube.append(Float(c.z)); cube.append(1)
        } } }
        let filter = CIFilter.colorCubeWithColorSpace()
        filter.inputImage = image
        filter.cubeDimension = Float(n)
        filter.cubeData = cube.withUnsafeBufferPointer { Data(buffer: $0) }
        filter.colorSpace = sRGB
        return filter.outputImage ?? image
    }

    static func cgImage(_ image: CIImage) throws -> CGImage {
        guard let result = context.createCGImage(image, from: image.extent.integral, format: .RGBA8, colorSpace: sRGB) else {
            throw EngineError.renderFailed
        }
        return result
    }

    /// Writes a full-size JPEG that keeps the original's date, camera and other details.
    static func writeEdited(from source: URL, to destination: URL, recipe: Recipe) throws {
        let edited = try cgImage(render(load(source), recipe: recipe))
        var info: [CFString: Any] = [:]
        if let src = CGImageSourceCreateWithURL(source as CFURL, nil),
           let original = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] { info = original }
        // Pixels are already upright.
        info[kCGImagePropertyOrientation] = 1
        if var tiff = info[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            tiff[kCGImagePropertyTIFFOrientation] = 1
            info[kCGImagePropertyTIFFDictionary] = tiff
        }
        info[kCGImageDestinationLossyCompressionQuality] = 0.93
        guard let dest = CGImageDestinationCreateWithURL(destination as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw EngineError.renderFailed
        }
        CGImageDestinationAddImage(dest, edited, info as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw EngineError.renderFailed }
    }

    static func resized(_ image: CIImage, longSide: CGFloat) -> CIImage {
        let scale = min(1, longSide / max(image.extent.width, image.extent.height))
        guard scale < 1 else { return image }
        let f = CIFilter.lanczosScaleTransform()
        f.inputImage = image
        f.scale = Float(scale)
        f.aspectRatio = 1
        guard let out = f.outputImage else { return image }
        let e = out.extent
        // Trim the half-transparent edge that resampling can leave.
        return out.cropped(to: CGRect(x: 0, y: 0, width: floor(e.maxX), height: floor(e.maxY)))
    }

    /// Prominent faces only, so a stranger in the background doesn't set the exposure.
    private static func faceBoxes(_ image: CIImage) -> [CGRect] {
        guard let cg = try? cgImage(resized(image, longSide: 1024)) else { return [] }
        let request = VNDetectFaceRectanglesRequest()
        try? VNImageRequestHandler(cgImage: cg).perform([request])
        let boxes = (request.results ?? []).map(\.boundingBox)
        let largest = boxes.map { $0.width * $0.height }.max() ?? 0
        return boxes.filter { $0.width * $0.height >= largest * 0.3 }
    }

    private static func median(_ luma: [Double], _ w: Int, _ h: Int, in box: CGRect) -> Double? {
        // The middle of the box is mostly skin; the edges are hair and background.
        let r = box.insetBy(dx: box.width * 0.2, dy: box.height * 0.2)
        let x0 = max(0, Int(r.minX * Double(w))), x1 = min(w, Int(r.maxX * Double(w)) + 1)
        let y0 = max(0, Int((1 - r.maxY) * Double(h))), y1 = min(h, Int((1 - r.minY) * Double(h)) + 1)
        guard x0 < x1, y0 < y1 else { return nil }
        var values = [Double]()
        for y in y0..<y1 { values += luma[(y * w + x0)..<(y * w + x1)] }
        values.sort()
        return values[values.count / 2]
    }
}
