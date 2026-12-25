import Foundation
import Observation
import Photos

@MainActor @Observable
final class CardModel {
    enum Phase: Equatable { case looking, noAccess, reading, ready, adding(done: Int, total: Int) }

    private(set) var phase = Phase.looking
    private(set) var photos: [CardPhoto] = []
    private(set) var alreadyAdded = 0
    private(set) var unreadable = 0
    var selected: Set<URL> = []
    var message: String?

    @ObservationIgnored private let finder = CardFinder.shared
    @ObservationIgnored private var removed = false

    var isAdding: Bool { if case .adding = phase { true } else { false } }

    struct Day: Identifiable {
        let id: Date
        let photos: [CardPhoto]
    }

    var days: [Day] {
        Dictionary(grouping: photos) { Calendar.current.startOfDay(for: $0.date ?? .distantPast) }
            .map { Day(id: $0.key, photos: $0.value) }
            .sorted { $0.id > $1.id }
    }

    /// Reads a card as soon as it's found, whether it's already plugged in or not.
    func start() async {
        finder.onDenied = { [weak self] in self?.phase = .noAccess }
        finder.onConnected = { [weak self] in
            self?.removed = false
            self?.phase = .reading
        }
        finder.onFiles = { [weak self] files in Task { await self?.read(files) } }
        finder.onProblem = { [weak self] in
            self?.clear()
            self?.message = "The card couldn't be read. Unplug it, then plug it in again."
        }
        finder.onRemoved = { [weak self] in
            guard let self else { return }
            removed = true
            // A copy that's under way stops by itself and says how far it got.
            if !isAdding { clear() }
        }
        await finder.start()
    }

    private func read(_ files: [URL]) async {
        let (contents, new) = await Task.detached(priority: .userInitiated) {
            let contents = CardReader.read(files)
            return (contents, PhotoLibrary.notYetAdded(contents.photos))
        }.value
        guard phase == .reading, !removed else { return }
        photos = new
        selected = Set(new.map(\.url))
        alreadyAdded = contents.photos.count - new.count
        unreadable = contents.unreadable
        phase = .ready
    }

    /// Copies the selected photos into Photos and returns their IDs there.
    func add() async -> [String] {
        let chosen = photos.filter { selected.contains($0.url) }
        guard phase == .ready, !chosen.isEmpty else { return [] }
        phase = .adding(done: 0, total: chosen.count)
        var ids: [String] = [], done = 0
        // Small groups, so only a few extra copies are on the phone at a time.
        while done < chosen.count {
            let group = Array(chosen[done..<min(done + 10, chosen.count)])
            do { ids += try await Task.detached { try await PhotoLibrary.add(group) }.value }
            catch {
                let added = Set(chosen[..<done].map(\.url))
                photos.removeAll { added.contains($0.url) }
                selected.subtract(added)
                alreadyAdded += added.count
                message = "\(done) of \(chosen.count) photos were added, then it stopped: \(error.localizedDescription) Your card hasn't changed."
                break
            }
            done += group.count
            phase = .adding(done: done, total: chosen.count)
        }
        phase = .ready
        if removed { clear() }
        return ids
    }

    func stop() {
        finder.stop()
        clear()
    }

    private func clear() {
        photos = []
        selected = []
        alreadyAdded = 0
        unreadable = 0
        phase = .looking
    }
}
