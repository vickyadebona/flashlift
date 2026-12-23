import SwiftUI

@main
struct FlashLiftApp: App {
    @State private var model = LibraryModel()
    @State private var isOpening = true

    var body: some Scene {
        WindowGroup {
            ZStack {
                BatchView(model: model)
                if isOpening {
                    OpeningView { withAnimation(.easeOut(duration: 0.3)) { isOpening = false } }
                        .transition(.opacity)
                        .zIndex(1)
                }
            }
        }
    }
}
