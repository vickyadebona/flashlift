import CoreImage
import Observation
import Photos
import SwiftUI

/// Kept outside the list, so a finished preview redraws one photo and not the whole grid.
@MainActor @Observable
final class Preview {
    var recipe: Recipe?
    var before: CGImage?
    var after: CGImage?
}

@MainActor
struct PhotoItem: @MainActor Identifiable {
    let asset: PHAsset
    let id: String
    let date: Date
    let preview = Preview()
    var selected = false
    /// Set when this photo has its own strength instead of the batch's.
    var ownStrength: Double?
    var failed = false

    var recipe: Recipe? { preview.recipe }
    var before: CGImage? { preview.before }
    var after: CGImage? { preview.after }

    init(asset: PHAsset, recipe: Recipe?) {
        self.asset = asset
        id = asset.localIdentifier
        date = asset.creationDate ?? .distantPast
        preview.recipe = recipe
    }
}

@MainActor @Observable
final class LibraryModel {
    enum Phase: Equatable { case idle, noAccess, scanning, ready, saving(done: Int, total: Int) }

    private(set) var phase = Phase.idle
    private(set) var items: [PhotoItem] = []
    private(set) var limitedAccess = false
    private(set) var uncheckedCount = 0
    private(set) var canLookFurther = false
    private(set) var sharable: [URL] = []
    var message: String?
    var strength = 1.0

    @ObservationIgnored private var library: PHFetchResult<PHAsset>?
    @ObservationIgnored private var nextIndex = -1
    @ObservationIgnored private var refreshing = false
    @ObservationIgnored private var redraw: Task<Void, Never>?
    /// Camera answers from earlier scans, so each photo's file is opened only once.
    @ObservationIgnored private var known = UserDefaults.standard.dictionary(forKey: "isKodak") as? [String: Bool] ?? [:]
    @ObservationIgnored private var recipes = RecipeStore.load()
    @ObservationIgnored private var storing: Task<Void, Never>?
    /// Finished previews, so scrolling back is instant. iOS empties it if memory runs low.
    @ObservationIgnored private let cache: NSCache<NSString, CachedPreview> = {
        let cache = NSCache<NSString, CachedPreview>()
        cache.totalCostLimit = 200 << 20
        return cache
    }()
    private let scanSize = 1000

    var selectedCount: Int { items.filter(\.selected).count }
    /// Photos that couldn't be read can't be selected, so they don't count against this.
    var allSelected: Bool { selectedCount > 0 && items.allSatisfy { $0.selected || $0.failed } }

    struct Day: Identifiable {
        let id: Date
        let items: [PhotoItem]
        var allSelected: Bool { items.allSatisfy { $0.selected || $0.failed } }
    }

    /// Newest day first, by the camera's clock.
    var days: [Day] {
        Dictionary(grouping: items) { Calendar.current.startOfDay(for: $0.date) }
            .map { Day(id: $0.key, items: $0.value.sorted { $0.date > $1.date }) }
            .sorted { $0.id > $1.id }
    }

    func refresh() async {
        // The permission prompt makes the app inactive then active, which calls this again.
        guard !refreshing, phase != .scanning else { return }
        if case .saving = phase { return }
        refreshing = true
        defer { refreshing = false }
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        guard status == .authorized || status == .limited else { phase = .noAccess; return }
        limitedAccess = status == .limited
        let photos = PhotoLibrary.allPhotos()
        library = photos
        nextIndex = photos.count - 1
        uncheckedCount = 0
        // Start from every Kodak photo already known. This drops ones edited or deleted elsewhere,
        // and brings back ones that were reverted in Photos, however old they are.
        var waiting: [String: PHAsset] = [:]
        let ids = Set(known.filter(\.value).keys).union(items.map(\.id))
        PHAsset.fetchAssets(withLocalIdentifiers: Array(ids), options: nil).enumerateObjects { asset, _, _ in
            if !asset.hasAdjustments { waiting[asset.localIdentifier] = asset }
        }
        items.removeAll { waiting[$0.id] == nil }
        let shown = Set(items.map(\.id))
        items += waiting.filter { !shown.contains($0.key) }.map { PhotoItem(asset: $0.value, recipe: recipes[$0.key]) }
        await lookFurther()
    }

    /// Shows photos just added from a card, already selected.
    func showAdded(_ ids: [String]) async {
        for id in ids { known[id] = true }
        UserDefaults.standard.set(known, forKey: "isKodak")
        // A check that's already running may have started before these were added.
        while refreshing || phase == .scanning { try? await Task.sleep(for: .milliseconds(100)) }
        await refresh()
        setSelected(true, for: Set(ids))
    }

    /// Checks the next stretch of the library, most recently added first.
    func lookFurther() async {
        guard let library, phase != .scanning else { return }
        phase = .scanning
        let stop = max(-1, nextIndex - scanSize)
        var shown = Set(items.map(\.id))
        while nextIndex > stop {
            var batch: [PHAsset] = []
            while nextIndex > stop, batch.count < 48 {
                batch.append(library.object(at: nextIndex))
                nextIndex -= 1
            }
            batch.removeAll { shown.contains($0.localIdentifier) || known[$0.localIdentifier] == false || $0.hasAdjustments }
            let unknown = batch.filter { known[$0.localIdentifier] == nil }
            for (id, answer) in await Self.checkCameras(unknown) {
                if let answer { known[id] = answer } else { uncheckedCount += 1 }
            }
            let found = batch.filter { known[$0.localIdentifier] == true }
            if !found.isEmpty {
                shown.formUnion(found.map(\.localIdentifier))
                items += found.map { PhotoItem(asset: $0, recipe: recipes[$0.localIdentifier]) }
            }
        }
        UserDefaults.standard.set(known, forKey: "isKodak")
        canLookFurther = nextIndex >= 0
        phase = .ready
    }

    /// Opens several files at a time, since most of the wait is for storage.
    nonisolated private static func checkCameras(_ assets: [PHAsset]) async -> [(String, Bool?)] {
        await withTaskGroup(of: (String, Bool?).self) { group in
            var waiting = assets.makeIterator(), results: [(String, Bool?)] = []
            for _ in 0..<6 {
                if let asset = waiting.next() { group.addTask { (asset.localIdentifier, await PhotoLibrary.isKodak(asset)) } }
            }
            for await result in group {
                results.append(result)
                if let asset = waiting.next() { group.addTask { (asset.localIdentifier, await PhotoLibrary.isKodak(asset)) } }
            }
            return results
        }
    }

    /// Called as a photo scrolls into view. Loading hundreds up front is slow and can run out of memory.
    func showPreview(_ id: String) async {
        guard let item = items.first(where: { $0.id == id }) else { return }
        if let saved = cache.object(forKey: id as NSString), saved.strength == item.ownStrength ?? strength {
            item.preview.before = saved.before
            item.preview.after = saved.after
            return
        }
        // Skips photos that are only flying past.
        try? await Task.sleep(for: .milliseconds(60))
        guard !Task.isCancelled else { return }
        await loadPreview(id)
    }

    func dropPreview(_ id: String) {
        guard let item = items.first(where: { $0.id == id }) else { return }
        item.preview.before = nil
        item.preview.after = nil
    }

    private func loadPreview(_ id: String) async {
        guard let item = items.first(where: { $0.id == id }), item.after == nil, !item.failed else { return }
        let asset = item.asset, strength = item.ownStrength ?? self.strength, chosen = item.recipe
        let result = await Task.detached(priority: .userInitiated) { () -> (Recipe, CGImage, CGImage)? in
            // Choosing an edit needs enough detail to find faces. Showing it again doesn't.
            guard let image = try? await PhotoLibrary.thumbnail(asset, longSide: chosen == nil ? 1024 : 480) else { return nil }
            return try? await PhotoEngine.work {
                let ci = CIImage(cgImage: image)
                let recipe = try chosen ?? Recipe(stats: PhotoEngine.analyze(ci))
                let small = PhotoEngine.resized(ci, longSide: 480)
                return try (recipe, PhotoEngine.cgImage(small), PhotoEngine.cgImage(PhotoEngine.render(small, recipe: recipe.scaled(by: strength))))
            }
        }.value
        guard let (recipe, before, after) = result else {
            update(id) { $0.failed = true; $0.selected = false }
            return
        }
        item.preview.recipe = recipe
        item.preview.before = before
        item.preview.after = after
        remember(id, before, after, strength)
        if chosen == nil {
            recipes[id] = recipe
            storing?.cancel()
            storing = Task {
                try? await Task.sleep(for: .seconds(1))
                if !Task.isCancelled { RecipeStore.save(recipes) }
            }
        }
        // The slider moved while this was loading.
        if let now = items.first(where: { $0.id == id }), (now.ownStrength ?? self.strength) != strength { redrawPreviews() }
    }

    private func remember(_ id: String, _ before: CGImage, _ after: CGImage, _ strength: Double) {
        cache.setObject(CachedPreview(before, after, strength), forKey: id as NSString,
                        cost: before.bytesPerRow * before.height + after.bytesPerRow * after.height)
    }

    func toggle(_ id: String) { update(id) { $0.selected.toggle() } }

    func setSelected(_ on: Bool, for ids: Set<String>) {
        for i in items.indices where ids.contains(items[i].id) && !items[i].failed { items[i].selected = on }
    }

    func setOwnStrength(_ value: Double, for id: String) {
        update(id) { $0.ownStrength = value }
        redrawPreviews()
    }

    /// Redraws the grid after a strength change. A newer change replaces an unfinished one.
    func redrawPreviews() {
        redraw?.cancel()
        redraw = Task {
            for item in items {
                guard !Task.isCancelled else { return }
                guard let recipe = item.recipe, let before = item.before else { continue }
                let s = item.ownStrength ?? strength
                let after = try? await PhotoEngine.work { try PhotoEngine.cgImage(PhotoEngine.render(CIImage(cgImage: before), recipe: recipe.scaled(by: s))) }
                guard !Task.isCancelled else { return }
                if let after, item.before != nil {
                    item.preview.after = after
                    remember(item.id, before, after, s)
                }
            }
        }
    }

    func save() async {
        let batch = items.filter(\.selected).map(\.id)
        guard phase == .ready, !batch.isEmpty else { return }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("share")
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        sharable = []
        phase = .saving(done: 0, total: batch.count)
        defer { phase = .ready }

        var edits: [PhotoLibrary.PreparedEdit] = [], failures = 0
        // One at a time: full-size photos use a lot of memory.
        for (n, id) in batch.enumerated() {
            defer { phase = .saving(done: n + 1, total: batch.count) }
            // Photos selected by day may never have been on screen, so they have no edit chosen yet.
            if let item = items.first(where: { $0.id == id }), item.recipe == nil {
                await loadPreview(id)
                dropPreview(id)
            }
            guard let item = items.first(where: { $0.id == id }), let chosen = item.recipe else { failures += 1; continue }
            let asset = item.asset, recipe = chosen.scaled(by: item.ownStrength ?? strength)
            do { edits.append(try await Task.detached { try await PhotoLibrary.prepare(asset, recipe: recipe, shareFolder: folder) }.value) }
            catch { failures += 1 }
        }
        guard !edits.isEmpty else { message = "None of the photos could be edited. Your photos haven't changed."; return }
        do {
            try await PhotoLibrary.commit(edits)
            let saved = Set(edits.map(\.asset.localIdentifier))
            items.removeAll { saved.contains($0.id) }
            sharable = edits.map(\.shareFile)
            if failures > 0 { message = "\(edits.count) saved. \(failures) couldn't be edited and are still in the list." }
        } catch let error as PHPhotosError where error.code == .userCancelled {
            message = "Nothing was saved, so your photos haven't changed."
        } catch {
            message = "The edits couldn't be saved: \(error.localizedDescription)"
        }
    }

    func clearSharable() { sharable = [] }

    private func update(_ id: String, _ change: (inout PhotoItem) -> Void) {
        if let i = items.firstIndex(where: { $0.id == id }) { change(&items[i]) }
    }
}

private final class CachedPreview {
    let before: CGImage, after: CGImage, strength: Double
    init(_ before: CGImage, _ after: CGImage, _ strength: Double) { self.before = before; self.after = after; self.strength = strength }
}

/// Edits already chosen, kept between launches.
private enum RecipeStore {
    /// Raise `version` when the way edits are chosen changes. A changed `Look` is noticed by itself.
    private struct File: Codable { var version = 1; var look = Look(); var recipes: [String: Recipe] }
    private static let url = URL.cachesDirectory.appending(path: "recipes.json")

    static func load() -> [String: Recipe] {
        guard let data = try? Data(contentsOf: url), let file = try? JSONDecoder().decode(File.self, from: data),
              file.version == File(recipes: [:]).version, file.look == Look() else { return [:] }
        return file.recipes
    }

    static func save(_ recipes: [String: Recipe]) {
        try? JSONEncoder().encode(File(recipes: recipes)).write(to: url)
    }
}
