import Foundation
import ImageCaptureCore

/// Watches for an SD card or camera being plugged in, the same way Photos does. It only asks to read.
@MainActor
final class CardFinder: NSObject {
    /// One for the whole app. iOS announces a card only once, so a second finder would never hear about it.
    static let shared = CardFinder()

    var onDenied: () -> Void = {}
    var onConnected: () -> Void = {}
    /// Gets the card's photo files once iOS has finished listing them.
    var onFiles: ([URL]) -> Void = { _ in }
    var onProblem: () -> Void = {}
    var onRemoved: () -> Void = {}

    private let browser = ICDeviceBrowser()
    private var card: ICCameraDevice?
    /// Whether the card screen is showing. The card is only connected to while it is.
    private var wanted = false

    func start() async {
        wanted = true
        if browser.isBrowsing { connect(); return }
        browser.delegate = self
        let status = await withCheckedContinuation { done in browser.requestContentsAuthorization { done.resume(returning: $0) } }
        guard wanted else { return }
        if status == .authorized { browser.start() } else { onDenied() }
    }

    /// Lets go of the card but keeps watching for it.
    func stop() {
        wanted = false
        card?.requestCloseSession()
    }

    private func found(_ device: ICDevice) {
        guard card == nil, let camera = device as? ICCameraDevice else { return }
        card = camera
        camera.delegate = self
        connect()
    }

    private func connect() {
        guard wanted, let card else { return }
        onConnected()
        // If it's still closing from last time, `closed` opens it again.
        if !card.hasOpenSession { card.requestOpenSession() }
    }

    private func opened(_ device: ICDevice, failed: Bool) async {
        guard wanted, let card, device === card else { return }
        if failed { onProblem() }
        // The list is only announced the first time, so use the one iOS already has.
        else if card.contentCatalogPercentCompleted == 100 { await list(card) }
    }

    private func closed(_ device: ICDevice) {
        if wanted, let card, device === card { card.requestOpenSession() }
    }

    private func disconnect(_ device: ICDevice) {
        guard device === card else { return }
        card = nil
        if wanted { onRemoved() }
    }

    private func list(_ camera: ICCameraDevice) async {
        guard wanted, camera === card else { return }
        var urls: [URL] = []
        for case let file as ICCameraFile in camera.mediaFiles ?? [] where CardReader.isPhoto(file.name ?? "") {
            let url = await withCheckedContinuation { done in file.requestSecurityScopedURL { url, _ in done.resume(returning: url) } }
            guard wanted, camera === card else { return }
            if let url { urls.append(url) }
        }
        onFiles(urls)
    }
}

extension CardFinder: ICDeviceBrowserDelegate, ICCameraDeviceDelegate {
    nonisolated func deviceBrowser(_ browser: ICDeviceBrowser, didAdd device: ICDevice, moreComing: Bool) { Task { @MainActor in found(device) } }
    nonisolated func deviceBrowser(_ browser: ICDeviceBrowser, didRemove device: ICDevice, moreGoing: Bool) { Task { @MainActor in disconnect(device) } }
    nonisolated func didRemove(_ device: ICDevice) { Task { @MainActor in disconnect(device) } }
    nonisolated func device(_ device: ICDevice, didOpenSessionWithError error: Error?) {
        let failed = error != nil
        Task { @MainActor in await opened(device, failed: failed) }
    }
    nonisolated func device(_ device: ICDevice, didCloseSessionWithError error: Error?) { Task { @MainActor in closed(device) } }
    nonisolated func deviceDidBecomeReady(withCompleteContentCatalog device: ICCameraDevice) { Task { @MainActor in await list(device) } }

    // Required by the protocol, but not needed here.
    nonisolated func cameraDevice(_ camera: ICCameraDevice, didAdd items: [ICCameraItem]) {}
    nonisolated func cameraDevice(_ camera: ICCameraDevice, didRemove items: [ICCameraItem]) {}
    nonisolated func cameraDevice(_ camera: ICCameraDevice, didRenameItems items: [ICCameraItem]) {}
    nonisolated func cameraDevice(_ camera: ICCameraDevice, didReceiveThumbnail thumbnail: CGImage?, for item: ICCameraItem, error: Error?) {}
    nonisolated func cameraDevice(_ camera: ICCameraDevice, didReceiveMetadata metadata: [AnyHashable: Any]?, for item: ICCameraItem, error: Error?) {}
    nonisolated func cameraDevice(_ camera: ICCameraDevice, didReceivePTPEvent eventData: Data) {}
    nonisolated func cameraDeviceDidChangeCapability(_ camera: ICCameraDevice) {}
    nonisolated func cameraDeviceDidRemoveAccessRestriction(_ device: ICDevice) {}
    nonisolated func cameraDeviceDidEnableAccessRestriction(_ device: ICDevice) {}
}
