import SwiftUI

@main
struct FlashLiftApp: App {
    @State private var model = LibraryModel()
    var body: some Scene {
        WindowGroup { BatchView(model: model) }
    }
}
