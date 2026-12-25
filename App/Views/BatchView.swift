import SwiftUI

struct BatchView: View {
    @Bindable var model: LibraryModel
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @State private var opened: Opened?
    @State private var confirmingLargeSave = false
    @State private var showingCard = false
    private struct Opened: Identifiable { let id: String }

    private var isSaving: Bool { if case .saving = model.phase { true } else { false } }

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("Kodak photos")
                .toolbar {
                    if model.phase != .noAccess {
                        ToolbarItem(placement: .topBarLeading) {
                            Button { showingCard = true } label: { Label("SD card", systemImage: "sdcard") }
                                .disabled(isSaving)
                        }
                    }
                    if !model.items.isEmpty {
                        ToolbarItem(placement: .primaryAction) {
                            Button(model.allSelected ? "Deselect all" : "Select all") {
                                model.setSelected(!model.allSelected, for: Set(model.items.map(\.id)))
                            }
                            .disabled(isSaving)
                        }
                    }
                }
                .safeAreaInset(edge: .bottom) { bottomBar }
        }
        .onChange(of: scenePhase, initial: true) { _, now in
            // Coming back from Photos with a new import should show it right away.
            if now == .active, !isSaving, opened == nil { Task { await model.refresh() } }
        }
        .sheet(isPresented: $showingCard) { CardView { ids in Task { await model.showAdded(ids) } } }
        .sheet(item: $opened) { PhotoDetailView(model: model, id: $0.id) }
        .alert(model.message ?? "", isPresented: Binding(get: { model.message != nil }, set: { if !$0 { model.message = nil } })) {
            Button("OK") {}
        }
    }

    @ViewBuilder private var content: some View {
        if model.phase == .noAccess {
            ContentUnavailableView {
                Label("Photo access is off", systemImage: "photo.badge.exclamationmark")
            } description: {
                Text("Allow access to all photos so your Kodak shots can be found and edited. They stay on your phone.")
            } actions: {
                #if os(iOS)
                Button("Open Settings") { openURL(URL(string: UIApplication.openSettingsURLString)!) }
                #endif
            }
        } else {
            // One scroll view for both cases, so pulling down works even when there's nothing to show.
            ScrollView {
                if model.items.isEmpty, model.phase == .ready {
                    ContentUnavailableView {
                        Label("No new Kodak photos", systemImage: "camera")
                    } description: {
                        Text("Plug in your SD card reader to add photos, or import them in the Photos app.")
                    } actions: {
                        Button("Add from SD card") { showingCard = true }.buttonStyle(.borderedProminent)
                        footer
                    }
                        .containerRelativeFrame(.vertical)
                } else {
                    photoGrid
                    footer.padding()
                }
            }
            .refreshable {
                // iOS can cancel a pull partway through. A separate task lets the check finish anyway.
                await Task { await model.refresh() }.value
            }
        }
    }

    private var photoGrid: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 3)], spacing: 3) {
            ForEach(model.days) { day in
                Section {
                    ForEach(day.items) { item in
                        PhotoCell(item: item, open: { opened = Opened(id: item.id) }, toggle: { model.toggle(item.id) })
                            .task { await model.showPreview(item.id) }
                            .onDisappear { model.dropPreview(item.id) }
                    }
                } header: { dayHeader(day) }
            }
        }
        .disabled(isSaving)
    }

    private func dayHeader(_ day: LibraryModel.Day) -> some View {
        HStack {
            VStack(alignment: .leading) {
                Text(day.id == Calendar.current.startOfDay(for: .distantPast) ? "No date" : day.id.formatted(date: .abbreviated, time: .omitted)).font(.headline)
                Text("\(day.items.count) \(day.items.count == 1 ? "photo" : "photos")").font(.footnote).foregroundStyle(.secondary)
            }
            Spacer()
            Button(day.allSelected ? "Deselect" : "Select") { model.setSelected(!day.allSelected, for: Set(day.items.map(\.id))) }
                .buttonStyle(.bordered)
        }
        .padding(.horizontal).padding(.top, 16).padding(.bottom, 6)
    }

    @ViewBuilder private var footer: some View {
        VStack(spacing: 10) {
            if model.phase == .scanning { ProgressView("Looking for Kodak photos…") }
            if model.limitedAccess { Text("Only the photos you've allowed are checked. You can allow all photos in Settings.") }
            if model.uncheckedCount > 0 { Text("\(model.uncheckedCount) photos stored only in iCloud weren't checked.") }
            if model.canLookFurther, model.phase == .ready {
                Button("Look through older photos") { Task { await model.lookFurther() } }.buttonStyle(.bordered)
            }
        }
        .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder private var bottomBar: some View {
        VStack(spacing: 12) {
            if !model.sharable.isEmpty, !isSaving {
                HStack {
                    Label("\(model.sharable.count) saved to Photos", systemImage: "checkmark.circle.fill")
                    Spacer()
                    ShareLink(items: model.sharable) { Text("Share") }.buttonStyle(.bordered)
                    Button { model.clearSharable() } label: { Image(systemName: "xmark").frame(width: 44, height: 44) }
                        .accessibilityLabel("Dismiss")
                }
            }
            if case .saving(let done, let total) = model.phase {
                ProgressView(value: Double(done), total: Double(total)) { Text("Editing \(min(done + 1, total)) of \(total)").monospacedDigit() }
            } else if !model.items.isEmpty {
                StrengthSlider(value: $model.strength) { model.redrawPreviews() }
                Button { if model.selectedCount > 60 { confirmingLargeSave = true } else { Task { await model.save() } } } label: {
                    Text(model.selectedCount == 0 ? "Select photos to save" : "Save \(model.selectedCount) \(model.selectedCount == 1 ? "edit" : "edits")")
                        .frame(maxWidth: .infinity)
                }
                .confirmationDialog("Save \(model.selectedCount) edits at once?", isPresented: $confirmingLargeSave, titleVisibility: .visible) {
                    Button("Save \(model.selectedCount) edits") { Task { await model.save() } }
                } message: {
                    Text("This can take a while and use several GB of space on your phone. Smaller batches are safer.")
                }
                .buttonStyle(.borderedProminent).controlSize(.large)
                .disabled(model.selectedCount == 0 || model.phase != .ready)
            }
        }
        .padding(model.items.isEmpty && model.sharable.isEmpty ? 0 : 16)
        .background(.bar)
    }
}

struct StrengthSlider: View {
    @Binding var value: Double
    var finished: () -> Void = {}
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "sun.min").accessibilityHidden(true)
            Slider(value: $value, in: 0...1.5) { Text("Edit strength") } onEditingChanged: { if !$0 { finished() } }
            Image(systemName: "sun.max").accessibilityHidden(true)
        }
        .foregroundStyle(.secondary)
    }
}

private struct PhotoCell: View {
    let item: PhotoItem
    let open: () -> Void
    let toggle: () -> Void

    var body: some View {
        Button(action: open) {
            Color.secondary.opacity(0.15)
                .aspectRatio(4 / 3, contentMode: .fit)
                .overlay {
                    if let image = item.after { Image(decorative: image, scale: 1).resizable().scaledToFill() }
                    else if item.failed { Image(systemName: "exclamationmark.triangle").foregroundStyle(.secondary) }
                    else { ProgressView() }
                }
                .clipped()
                .overlay { if item.selected { Rectangle().strokeBorder(Color.accentColor, lineWidth: 4) } }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(item.recipe == nil)
        .accessibilityLabel(item.failed ? "Photo couldn't be read" : "Compare photo")
        .overlay(alignment: .topTrailing) {
            if !item.failed {
                Button(action: toggle) {
                    Image(systemName: item.selected ? "checkmark.circle.fill" : "circle")
                        .font(.title2).symbolRenderingMode(.palette)
                        .foregroundStyle(.white, item.selected ? Color.accentColor : .white)
                        .shadow(radius: 2).frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(item.selected ? "Selected" : "Not selected")
            }
        }
    }
}
