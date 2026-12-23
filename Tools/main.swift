import CoreImage
import Foundation

// swift run flashlift <photo or folder>... [--out folder] [--strength 1.0]
// Writes each edit plus a before/after image, and prints what was measured.
var inputs: [URL] = [], out = URL(fileURLWithPath: "out"), strength = 1.0
var args = Array(CommandLine.arguments.dropFirst())
while !args.isEmpty {
    let a = args.removeFirst()
    if a == "--out", !args.isEmpty { out = URL(fileURLWithPath: args.removeFirst()) }
    else if a == "--strength", !args.isEmpty { strength = Double(args.removeFirst()) ?? 1 }
    else {
        let url = URL(fileURLWithPath: a)
        let isFolder = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
        inputs += isFolder ? (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? [] : [url]
    }
}
inputs = inputs.filter { ["jpg", "jpeg", "heic", "png"].contains($0.pathExtension.lowercased()) }
    .sorted { $0.lastPathComponent < $1.lastPathComponent }
guard !inputs.isEmpty else { print("No photos found."); exit(1) }
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

for url in inputs {
    let name = url.deletingPathExtension().lastPathComponent
    do {
        let started = Date()
        let image = try PhotoEngine.load(url)
        let stats = try PhotoEngine.analyze(image)
        let recipe = Recipe(stats: stats).scaled(by: strength)
        try PhotoEngine.writeEdited(from: url, to: out.appendingPathComponent(name + "-edited.jpg"), recipe: recipe)
        let seconds = Date().timeIntervalSince(started)
        let before = PhotoEngine.resized(image, longSide: 1000)
        let after = PhotoEngine.render(before, recipe: recipe)
        let pair = after.transformed(by: .init(translationX: before.extent.width + 12, y: 0)).composited(over: before)
        try PhotoEngine.context.writeJPEGRepresentation(of: pair, to: out.appendingPathComponent(name + "-compare.jpg"), colorSpace: PhotoEngine.sRGB)
        print(String(format: "%@  mean %.2f  highlights %.2f  dark %.0f%%  faces %@  ->  gain %.2f (shadows %.2f)  blacks +%.3f  (%.1fs)", name, stats.mean, stats.highlights,
                     stats.darkShare * 100, stats.faces.map { String(format: "%.2f", $0) }.joined(separator: ","), recipe.gain, recipe.shadowGain, recipe.blackLift, seconds))
    } catch { print("\(name): \(error.localizedDescription)") }
}
