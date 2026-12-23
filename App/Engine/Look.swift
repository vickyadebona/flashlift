import Foundation

/// Taste settings, shared by every photo. Tune these against real FZ55 shots.
struct Look: Codable, Equatable {
    /// Brightness (0...1, sRGB) that dark photos are pulled toward.
    var goal = 0.50
    /// How much of the distance to `goal` to cover. Below 1 so night shots still look like
    /// night, and so different skin tones stay different instead of being evened out.
    var pull = 0.65
    var maxGain = 3.5
    /// How far pure black is raised in a photo with heavy shadows.
    var blackLift = 0.05
    /// Highlights are kept under this where possible.
    var highlightCeiling = 0.93
    var brightestFace = 0.85
    var vibrance = 0.12
    /// Also lift dark areas when the main face is already well lit, as with flash.
    var liftsDarkScenes = true
}

/// Measurements from one photo. All values are 0...1 sRGB luma.
struct PhotoStats: Equatable {
    var mean: Double
    var highlights: Double
    /// Share of the frame that is nearly black.
    var darkShare: Double
    /// Median brightness of each prominent face.
    var faces: [Double]
}

/// The edit chosen for one photo.
struct Recipe: Codable, Equatable {
    var gain: Double
    /// Used in dark areas, so a bright tablecloth doesn't keep a face in shadow.
    var shadowGain: Double
    var blackLift: Double
    var vibrance: Double

    init(gain: Double, shadowGain: Double? = nil, blackLift: Double, vibrance: Double) {
        self.gain = gain; self.shadowGain = shadowGain ?? gain
        self.blackLift = blackLift; self.vibrance = vibrance
    }

    init(stats: PhotoStats, look: Look = Look()) {
        // Expose for the darkest prominent face, with some weight on the whole scene.
        let current = min(max(stats.faces.min().map { 0.7 * $0 + 0.3 * stats.mean } ?? stats.mean, 0.02), 0.98)
        var gain = 1.0
        if current < look.goal {
            gain = Self.gain(from: current, to: current + look.pull * (look.goal - current))
        }
        shadowGain = min(gain, look.maxGain)
        if look.liftsDarkScenes, stats.mean < look.goal {
            let scene = min(max(stats.mean, 0.02), 0.98)
            shadowGain = max(shadowGain, min(look.maxGain, Self.gain(from: scene, to: scene + look.pull * (look.goal - scene))))
        }
        gain = min(gain, look.maxGain, max(1.6, Self.gain(from: stats.highlights, to: look.highlightCeiling)))
        if let brightest = stats.faces.max() {
            gain = min(gain, Self.gain(from: brightest, to: look.brightestFace))
        }
        self.gain = max(1, gain)
        blackLift = look.blackLift * min(1, stats.darkShare / 0.15)
        vibrance = look.vibrance
    }

    func scaled(by strength: Double) -> Recipe {
        Recipe(gain: 1 + (gain - 1) * strength, shadowGain: 1 + (shadowGain - 1) * strength,
               blackLift: blackLift * strength, vibrance: vibrance * strength)
    }

    /// The gain that makes `brighten` map one brightness to another.
    static func gain(from: Double, to: Double) -> Double {
        let f = min(max(from, 0.001), 0.999), t = min(max(to, 0.001), 0.999)
        return t * (1 - f) / (f * (1 - t))
    }

    /// Lifts shadows most and flattens out toward white, so it can never clip a highlight.
    func brighten(_ v: Double) -> Double { gain * v / (1 + (gain - 1) * v) }

    /// The FZ55's darks lean green: teal in black hair, olive in black clothing. Lifting them
    /// makes it obvious, so the tint is taken out first, fading away toward the midtones.
    /// Skin has clearly more red than green, however dark it is, so it falls outside both steps.
    private func withoutShadowTint(_ rgb: SIMD3<Double>) -> SIMD3<Double> {
        let top = rgb.max()
        guard gain > 1, top > 0 else { return rgb }
        // The tint is faint. Anything more colorful is really green, like a plant or a sign.
        let faint = Self.fade(top - rgb.min(), from: 0.2, to: 0.1)
        let strength = Self.fade(top, from: 0.45, to: 0.2) * faint * min(1, (gain - 1) / 0.3)
        guard strength > 0 else { return rgb }
        // 1 where red doesn't lead green, 0 by the time it leads as much as it does in skin.
        let greenish = Self.greenish(rgb)
        var out = rgb + (SIMD3(repeating: Self.luma(rgb)) - rgb) * (0.8 * strength * greenish)
        // Any green left above what red and blue support comes down to meet them.
        out.y -= max(0, out.y - (out.x + out.z) / 2) * strength * greenish
        let y = Self.luma(out)
        return y > 0 ? out * (Self.luma(rgb) / y) : rgb
    }

    private static func greenish(_ c: SIMD3<Double>) -> Double { fade((c.x - c.y) / max(c.max(), 0.001), from: 0.17, to: 0.04) }

    /// 0 at `from`, 1 at `to`, smooth between.
    private static func fade(_ v: Double, from: Double, to: Double) -> Double {
        let t = min(max((v - from) / (to - from), 0), 1)
        return t * t * (3 - 2 * t)
    }

    func apply(_ original: SIMD3<Double>) -> SIMD3<Double> {
        let rgb = withoutShadowTint(original)
        // Scaling all channels together keeps clothing colors rich. Curving each channel is
        // softer. A mix avoids both neon and washed-out results. The scale follows the
        // strongest channel, because a deep red's overall brightness is low and would push it to neon.
        let scaled = rgb * (gain / (1 + (gain - 1) * rgb.max()))
        let curved = SIMD3(brighten(rgb.x), brighten(rgb.y), brighten(rgb.z))
        var out = scaled * 0.5 + curved * 0.5

        let mid = Self.luma(out)
        let saturation = out.max() > 0 ? (out.max() - out.min()) / out.max() : 0
        out = SIMD3(repeating: mid) + (out - SIMD3(repeating: mid)) 
            * (1 + vibrance * (1 - min(1, saturation)) * Self.fade(rgb.max(), from: 0.15, to: 0.45))
            // Lifted shadows look artificial if their color grows as much as their brightness.
            // Skin is left out, because less color would make it look ashy.
            * (1 - 0.18 * Self.greenish(rgb) * min(1, (gain - 1) / 1.5) * Self.fade(rgb.max(), from: 0.45, to: 0.15))

        // Soften the blacks, fading out by the midtones.
        let shadow = max(0, 1 - mid / 0.45)
        out += SIMD3(repeating: blackLift * shadow * shadow)

        // Pull out-of-range colors toward gray at the same brightness rather than clipping.
        let l = min(max(Self.luma(out), 0), 1), gray = SIMD3(repeating: l)
        if out.max() > 1, out.max() > l { out = gray + (out - gray) * ((1 - l) / (out.max() - l)) }
        if out.min() < 0, out.min() < l { out = gray + (out - gray) * (l / (l - out.min())) }
        return out.clamped(lowerBound: .zero, upperBound: .one)
    }

    static func luma(_ c: SIMD3<Double>) -> Double { 0.2126 * c.x + 0.7152 * c.y + 0.0722 * c.z }
}
