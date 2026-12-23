import CoreImage
import SwiftUI

/// One photo, large. Hold it to see the original.
struct PhotoDetailView: View {
    let model: LibraryModel
    let id: String
    @Environment(\.dismiss) private var dismiss
    @State private var strength = 1.0
    @State private var before: CGImage?
    @State private var after: CGImage?
    @State private var showOriginal = false

    private var item: PhotoItem? { model.items.first { $0.id == id } }

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                ZStack {
                    if let image = showOriginal ? (before ?? item?.before) : (after ?? item?.after) {
                        Image(decorative: image, scale: 1).resizable().scaledToFit()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { _ in showOriginal = true }.onEnded { _ in showOriginal = false })
                .accessibilityElement()
                .accessibilityLabel(showOriginal ? "Original photo" : "Edited photo")
                .accessibilityAction(named: "Switch between original and edited") { showOriginal.toggle() }

                Text(showOriginal ? "Original" : "Hold the photo to see the original").font(.footnote).foregroundStyle(.secondary)
                StrengthSlider(value: $strength) { model.setOwnStrength(strength, for: id) }
            }
            .padding()
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .task {
            strength = item?.ownStrength ?? model.strength
            guard let asset = item?.asset else { return }
            before = await Task.detached { try? await PhotoLibrary.preview(asset, longSide: 1600) }.value
        }
        .task(id: Draw(strength: strength, loaded: before != nil)) {
            guard let before, let recipe = item?.recipe else { return }
            // Skips in-between slider positions so the preview keeps up.
            try? await Task.sleep(for: .milliseconds(30))
            guard !Task.isCancelled else { return }
            let s = strength
            let image = try? await PhotoEngine.work { try PhotoEngine.cgImage(PhotoEngine.render(CIImage(cgImage: before), recipe: recipe.scaled(by: s))) }
            if !Task.isCancelled, let image { after = image }
        }
    }

    private struct Draw: Equatable { let strength: Double; let loaded: Bool }
}
