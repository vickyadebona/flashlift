import SwiftUI

/// Picks photos on an SD card to copy into Photos.
struct CardView: View {
    /// Gets the Photos IDs of whatever was added.
    let added: ([String]) -> Void
    @State private var model = CardModel()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("SD card")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(model.isAdding) }
                    if !model.photos.isEmpty {
                        ToolbarItem(placement: .primaryAction) {
                            let all = model.selected.count == model.photos.count
                            Button(all ? "Deselect all" : "Select all") { model.selected = all ? [] : Set(model.photos.map(\.url)) }
                                .disabled(model.isAdding)
                        }
                    }
                }
                .safeAreaInset(edge: .bottom) { if !model.photos.isEmpty { bottomBar } }
        }
        .interactiveDismissDisabled(model.isAdding)
        .alert(model.message ?? "", isPresented: Binding(get: { model.message != nil }, set: { if !$0 { model.message = nil } })) {
            Button("OK") {}
        }
        .task { await model.start() }
        .onDisappear { model.stop() }
    }

    @ViewBuilder private var content: some View {
        if model.phase == .looking {
            ContentUnavailableView {
                Label("Plug in your SD card", systemImage: "sdcard")
            } description: {
                Text("Connect a card reader to your iPhone. Your Kodak photos will appear here.")
            } actions: { ProgressView() }
        } else if model.phase == .noAccess {
            ContentUnavailableView {
                Label("Card access is off", systemImage: "sdcard")
            } description: {
                Text("Allow FlashLift to use connected cameras and cards in Settings.")
            } actions: {
                Button("Open Settings") { openURL(URL(string: UIApplication.openSettingsURLString)!) }
            }
        } else if model.phase == .reading {
            ProgressView("Reading the card…").frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if model.photos.isEmpty {
            ContentUnavailableView {
                Label("No new Kodak photos", systemImage: "sdcard")
            } description: { notes }
        } else {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), spacing: 3)], spacing: 3) {
                    ForEach(model.days) { day in
                        Section {
                            ForEach(day.photos) { photo in
                                CardCell(photo: photo, selected: model.selected.contains(photo.url)) {
                                    model.selected.formSymmetricDifference([photo.url])
                                }
                            }
                        } header: { dayHeader(day) }
                    }
                }
                .disabled(model.isAdding)
                notes.font(.footnote).foregroundStyle(.secondary).padding()
            }
        }
    }

    @ViewBuilder private var notes: some View {
        VStack(spacing: 6) {
            if model.alreadyAdded > 0 { Text("\(model.alreadyAdded) already in Photos.") }
            if model.unreadable > 0 { Text("\(model.unreadable) couldn't be read.") }
        }
    }

    private func dayHeader(_ day: CardModel.Day) -> some View {
        let urls = Set(day.photos.map(\.url)), all = urls.isSubset(of: model.selected)
        return HStack {
            VStack(alignment: .leading) {
                Text(day.id == Calendar.current.startOfDay(for: .distantPast) ? "No date" : day.id.formatted(date: .abbreviated, time: .omitted)).font(.headline)
                Text("\(urls.count) \(urls.count == 1 ? "photo" : "photos")").font(.footnote).foregroundStyle(.secondary)
            }
            Spacer()
            Button(all ? "Deselect" : "Select") { if all { model.selected.subtract(urls) } else { model.selected.formUnion(urls) } }
                .buttonStyle(.bordered)
        }
        .padding(.horizontal).padding(.top, 16).padding(.bottom, 6)
    }

    private var bottomBar: some View {
        VStack(spacing: 8) {
            if case .adding(let done, let total) = model.phase {
                ProgressView(value: Double(done), total: Double(total)) { Text("Added \(done) of \(total). Keep the card plugged in.").monospacedDigit() }
            } else {
                let count = model.selected.count
                Button {
                    Task {
                        let ids = await model.add()
                        if !ids.isEmpty { added(ids) }
                        if model.message == nil { dismiss() }
                    }
                } label: {
                    Text(count == 0 ? "Select photos to add" : "Add \(count) \(count == 1 ? "photo" : "photos")").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).controlSize(.large).disabled(count == 0)
                Text("Copies go to Photos. Nothing on the card changes.").font(.footnote).foregroundStyle(.secondary)
            }
        }
        .padding().background(.bar)
    }
}

private struct CardCell: View {
    let photo: CardPhoto
    let selected: Bool
    let toggle: () -> Void
    @State private var image: CGImage?

    var body: some View {
        Button(action: toggle) {
            Color.secondary.opacity(0.15)
                .aspectRatio(4 / 3, contentMode: .fit)
                .overlay { if let image { Image(decorative: image, scale: 1).resizable().scaledToFill() } }
                .clipped()
                .overlay { if selected { Rectangle().strokeBorder(Color.accentColor, lineWidth: 3) } }
                .overlay(alignment: .topTrailing) {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.title3).symbolRenderingMode(.palette)
                        .foregroundStyle(.white, selected ? Color.accentColor : .white)
                        .shadow(radius: 2).padding(6)
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(photo.name)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .task {
            // Skips photos that are only flying past.
            try? await Task.sleep(for: .milliseconds(60))
            guard !Task.isCancelled, image == nil else { return }
            let url = photo.url
            image = try? await PhotoEngine.work { CardReader.thumbnail(url, longSide: 360) }
        }
        .onDisappear { image = nil }
    }
}
