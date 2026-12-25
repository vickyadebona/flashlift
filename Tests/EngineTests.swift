import CoreImage
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import flashlift

@Suite struct EngineTests {
    let dark = PhotoStats(mean: 0.18, highlights: 0.7, darkShare: 0.5, faces: [])

    @Test func darkPhotosGetBrighterAndBrightOnesAreLeftAlone() {
        #expect(Recipe(stats: dark).gain > 1.5)
        #expect(Recipe(stats: PhotoStats(mean: 0.6, highlights: 0.95, darkShare: 0, faces: [0.6])).gain == 1)
    }

    @Test func toneOrderIsKeptAndNothingClips() {
        let recipe = Recipe(gain: 3.5, blackLift: 0.075, vibrance: 0.18)
        var last = -1.0
        for i in 0...254 {
            let v = recipe.apply(SIMD3(repeating: Double(i) / 255)).x
            #expect(v > last && v < 1)
            last = v
        }
    }

    @Test func deepColorsBrightenWithoutTurningNeon() {
        let red = Recipe(gain: 3.5, blackLift: 0.05, vibrance: 0.12).apply(SIMD3(0.44, 0, 0))
        #expect(red.x > 0.6 && red.x < 0.85)
        #expect(red.y < 0.15 && red.z < 0.15)
    }

    /// A gray ramp beside white: the ramp must stay in order, get more lift than the
    /// highlight-limited edit gives, and leave the white alone.
    @Test func shadowsLiftSeparatelyFromHighlights() throws {
        var recipe = Recipe(gain: 1.6, shadowGain: 3.5, blackLift: 0.05, vibrance: 0)
        let w = 512, h = 64
        var px = [UInt8](repeating: 255, count: w * h * 4)
        for y in 0..<h { for x in 0..<w { for c in 0..<3 { px[(y * w + x) * 4 + c] = UInt8(x / 2) } } }
        let image = CIImage(bitmapData: Data(px), bytesPerRow: w * 4, size: CGSize(width: w, height: h), format: .RGBA8, colorSpace: PhotoEngine.sRGB)
        func row(_ r: Recipe) -> [Int] {
            var out = [UInt8](repeating: 0, count: w * h * 4)
            PhotoEngine.context.render(PhotoEngine.render(image, recipe: r), toBitmap: &out, rowBytes: w * 4, bounds: image.extent, format: .RGBA8, colorSpace: PhotoEngine.sRGB)
            return (0..<w).map { Int(out[(32 * w + $0) * 4]) }
        }
        let local = row(recipe)
        recipe.shadowGain = recipe.gain
        let plain = row(recipe)
        for x in stride(from: 8, to: w - 8, by: 8) { #expect(local[x] >= local[x - 8]) }
        #expect(local[80] > plain[80] + 25)
        #expect(abs(local[400] - plain[400]) <= 2)
        #expect(local[500] < 255)
    }

    @Test func blackHairStaysNeutralAndDarkSkinKeepsItsColor() {
        let lifted = Recipe(gain: 2.5, blackLift: 0.05, vibrance: 0.12)
        let hair = lifted.apply(SIMD3(0.03, 0.10, 0.07))
        #expect(hair.max() - hair.min() < 0.06)
        let skin = SIMD3(0.20, 0.12, 0.09), after = lifted.apply(skin)
        #expect(after.x > after.y && after.y > after.z)
        #expect(after.x - after.z > skin.x - skin.z)
    }

    @Test func blackClothesLoseTheirOliveTintButSkinIsUntouched() {
        let lifted = Recipe(gain: 3, blackLift: 0.05, vibrance: 0.12)
        let coat = lifted.apply(SIMD3(0.15, 0.145, 0.07))
        #expect(coat.y - (coat.x + coat.z) / 2 < 0.02)
        // Same hue order and nearly the same red-to-green balance for a range of dark skin.
        for skin in [SIMD3(0.12, 0.07, 0.05), SIMD3(0.22, 0.14, 0.10), SIMD3(0.35, 0.23, 0.17)] {
            let after = lifted.apply(skin)
            #expect(after.x > after.y * 1.2 && after.y > after.z)
        }
    }

    @Test func realGreensSurvive() {
        let teal = Recipe(gain: 2.5, blackLift: 0.05, vibrance: 0.12).apply(SIMD3(0.08, 0.34, 0.30))
        #expect(teal.y - teal.x > 0.25)
    }

    @Test func litFaceStillLetsDarkSceneLift() {
        let flash = PhotoStats(mean: 0.21, highlights: 0.76, darkShare: 0.46, faces: [0.55])
        var moody = Look()
        moody.liftsDarkScenes = false
        #expect(Recipe(stats: flash).shadowGain > 2)
        #expect(Recipe(stats: flash).gain == Recipe(stats: flash, look: moody).gain)
    }

    @Test func aDarkFaceGetsMoreLiftThanTheSceneAlone() {
        var withFace = dark
        withFace.mean = 0.35
        let scene = Recipe(stats: withFace).gain
        withFace.faces = [0.15, 0.4]
        #expect(Recipe(stats: withFace).gain > scene)
    }

    @Test func skinTonesStayDistinct() {
        let r = Recipe(stats: PhotoStats(mean: 0.25, highlights: 0.7, darkShare: 0.3, faces: [0.2, 0.45]))
        #expect(r.brighten(0.45) - r.brighten(0.2) > 0.15)
        #expect(r.brighten(0.45) <= 0.85)
    }

    @Test func strengthZeroChangesNothing() {
        let c = SIMD3(0.3, 0.1, 0.6), d = Recipe(stats: dark).scaled(by: 0).apply(c) - c
        #expect(abs(d.x) + abs(d.y) + abs(d.z) < 1e-9)
    }

    @Test func fileKeepsCameraDetailsAndIsUpright() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let a = dir.appendingPathComponent("a.jpg"), b = dir.appendingPathComponent("b.jpg")
        let img = CIImage(color: CIColor(red: 0.2, green: 0.12, blue: 0.1)).cropped(to: CGRect(x: 0, y: 0, width: 400, height: 300))
        let dest = CGImageDestinationCreateWithURL(a as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, try PhotoEngine.cgImage(img), [
            kCGImagePropertyOrientation: 6,
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "JK Imaging, Ltd.", kCGImagePropertyTIFFModel: "KODAK PIXPRO FZ55"],
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2026:12:20 21:00:00"],
        ] as CFDictionary)
        #expect(CGImageDestinationFinalize(dest))

        let stats = try PhotoEngine.analyze(PhotoEngine.load(a))
        try PhotoEngine.writeEdited(from: a, to: b, recipe: Recipe(stats: stats))
        #expect(CameraMatch.isKodak(try Data(contentsOf: b), complete: true) == true)
        let p = CGImageSourceCopyPropertiesAtIndex(CGImageSourceCreateWithURL(b as CFURL, nil)!, 0, nil) as! [CFString: Any]
        #expect(p[kCGImagePropertyPixelWidth] as? Int == 300 && p[kCGImagePropertyPixelHeight] as? Int == 400)
        #expect((p[kCGImagePropertyOrientation] as? Int ?? 1) == 1)
        #expect((p[kCGImagePropertyExifDictionary] as? [CFString: Any])?[kCGImagePropertyExifDateTimeOriginal] as? String == "2026:12:20 21:00:00")
        #expect(try PhotoEngine.analyze(PhotoEngine.load(b)).mean > stats.mean + 0.1)
    }

    @Test func otherCamerasAreIgnored() throws {
        let data = NSMutableData()
        let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)!
        let img = try PhotoEngine.cgImage(CIImage(color: .gray).cropped(to: CGRect(x: 0, y: 0, width: 8, height: 8)))
        CGImageDestinationAddImage(dest, img, [kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "Apple"]] as CFDictionary)
        CGImageDestinationFinalize(dest)
        #expect(CameraMatch.isKodak(data as Data, complete: true) == false)
    }

    @Test func cardShowsOnlyKodakPhotosNewestFirst() throws {
        let card = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let photos = card.appendingPathComponent("DCIM/100_FZ55")
        try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: card) }
        func write(_ name: String, make: String, date: String?) throws {
            let dest = CGImageDestinationCreateWithURL(photos.appendingPathComponent(name) as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
            var info: [CFString: Any] = [kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: make]]
            if let date { info[kCGImagePropertyExifDictionary] = [kCGImagePropertyExifDateTimeOriginal: date] }
            CGImageDestinationAddImage(dest, try PhotoEngine.cgImage(CIImage(color: .gray).cropped(to: CGRect(x: 0, y: 0, width: 64, height: 48))), info as CFDictionary)
            #expect(CGImageDestinationFinalize(dest))
        }
        try write("100_0001.JPG", make: "JK Imaging, Ltd.", date: "2026:12:20 21:00:00")
        try write("100_0002.JPG", make: "JK Imaging, Ltd.", date: "2026:12:21 21:00:00")
        try write("100_0003.JPG", make: "JK Imaging, Ltd.", date: nil)
        try write("IMG_1.JPG", make: "Apple", date: "2026:12:22 21:00:00")
        try write("._100_0001.JPG", make: "JK Imaging, Ltd.", date: "2026:12:20 21:00:00")
        try Data("not a photo".utf8).write(to: photos.appendingPathComponent("100_0004.JPG"))
        try Data("video".utf8).write(to: photos.appendingPathComponent("100_0005.MOV"))

        let files = try FileManager.default.contentsOfDirectory(at: photos, includingPropertiesForKeys: nil)
        let found = CardReader.read(files)
        #expect(found.photos.map(\.name) == ["100_0002.JPG", "100_0001.JPG", "100_0003.JPG"])
        #expect(found.unreadable == 1)
        #expect(CardReader.thumbnail(found.photos[0].url, longSide: 32)?.width == 32)
        // An unplugged card's files count as unreadable, not as missing.
        #expect(CardReader.read([card.appendingPathComponent("unplugged.JPG")]).unreadable == 1)
    }

    @Test func sameShotNeedsANearbyDate() {
        let date = Date(timeIntervalSince1970: 1_797_800_000)
        #expect(CardReader.sameShot(date, date.addingTimeInterval(8 * 3600)))
        #expect(!CardReader.sameShot(date, date.addingTimeInterval(3 * 86400)))
        #expect(!CardReader.sameShot(date, nil))
    }

    /// Many photos at once used to freeze the app.
    @Test(.timeLimit(.minutes(1))) func manyPhotosAtOnceAllFinish() async throws {
        let image = try PhotoEngine.cgImage(CIImage(color: .gray).cropped(to: CGRect(x: 0, y: 0, width: 1024, height: 768)))
        let finished = try await withThrowingTaskGroup(of: PhotoStats.self) { group in
            for _ in 0..<40 { group.addTask { try await PhotoEngine.work { try PhotoEngine.analyze(CIImage(cgImage: image)) } } }
            return try await group.reduce(0) { n, _ in n + 1 }
        }
        #expect(finished == 40)
    }
}
