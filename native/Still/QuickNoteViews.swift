import SwiftUI

struct NotebookDestination: Identifiable, Equatable {
    let id: UUID
    let pageID: UUID
}

struct PlacedNoteTarget: Identifiable, Hashable { let id: UUID; let pageID: UUID }

/// Choose the actual destination page, rather than appending a flattened image.
struct QuickNoteDestinationView: View {
    @ObservedObject var store: NotebookStore
    let sourceID: UUID
    let sourcePageID: UUID
    let placed: (NotebookDestination) -> Void
    var body: some View {
        List {
            Section {
                Text("Place an editable copy. Your original stays in Quick Notes.").foregroundStyle(.secondary)
            }
            ForEach(store.library.notebooks.filter { $0.kind != .quickNote && $0.deletedAt == nil && !NotebookPIN.isLocked($0.id) }) { book in
                Section(book.title) {
                    ForEach(Array(book.pages.enumerated()), id: \.element.id) { index, page in
                        Button {
                            do {
                                try store.placeQuickNote(sourceID: sourceID, sourcePageID: sourcePageID, bookID: book.id, pageID: page.id)
                                store.saveNow(); placed(NotebookDestination(id: book.id, pageID: page.id))
                            } catch { store.error = error.localizedDescription }
                        } label: {
                            HStack(spacing: 16) {
                                Image(uiImage: PageRenderer.image(page: page, assets: store.assets)).resizable().scaledToFit().frame(width: 42, height: 56)
                                Text("Page \(index + 1)"); Spacer(); Image(systemName: "arrow.down.doc")
                            }
                        }.accessibilityLabel("Place in \(book.title), page \(index + 1)")
                    }
                }
            }
        }.overlay {
            if !store.library.notebooks.contains(where: { $0.kind != .quickNote && $0.deletedAt == nil && !NotebookPIN.isLocked($0.id) }) {
                ContentUnavailableView("No destination notebooks", systemImage: "book.closed", description: Text("Create a notebook to place this quick note."))
            }
        }
    }
}

struct QuickNotesOnPageView: View {
    @ObservedObject var store: NotebookStore
    let bookID: UUID
    let pageID: UUID
    @State private var newPlacement: UUID?
    private var page: NotePage? { store.pageContent(bookID: bookID, pageID: pageID) }
    var body: some View {
        List {
            Section("Placement history") { PlacementHistoryControls(store: store, bookID: bookID, pageID: pageID) }
            Section("On this page") {
                if (page?.quickNotes ?? []).isEmpty { Text("No quick notes on this page.").foregroundStyle(.secondary) }
                ForEach(page?.quickNotes ?? []) { note in
                    NavigationLink {
                        QuickNotePlacementView(store: store, bookID: bookID, pageID: pageID, noteID: note.id)
                    } label: {
                        HStack {
                            Image(uiImage: PageRenderer.image(page: note.content, assets: store.assets)).resizable().scaledToFit().frame(width: 36, height: 48)
                            VStack(alignment: .leading) { Text(note.title); Text("Move, resize or edit").font(.caption).foregroundStyle(.secondary) }
                        }
                    }.accessibilityLabel("Placed note: \(note.title)")
                }
            }
            Section("Place a copy from Quick Notes") {
                let sources = store.library.notebooks.filter { $0.kind == .quickNote && $0.deletedAt == nil && !NotebookPIN.isLocked($0.id) }
                if sources.isEmpty { Text("No quick notes.").foregroundStyle(.secondary) }
                ForEach(sources) { book in
                    ForEach(Array(book.pages.enumerated()), id: \.element.id) { index, source in
                        Button {
                            do {
                                newPlacement = try store.placeQuickNote(sourceID: book.id, sourcePageID: source.id, bookID: bookID, pageID: pageID)
                            } catch { store.error = error.localizedDescription }
                        } label: { Label(book.title + (book.pages.count > 1 ? " · Page \(index + 1)" : ""), systemImage: "plus.square.on.square") }
                    }
                }
            }
        }
        .navigationDestination(isPresented: Binding(get: { newPlacement != nil }, set: { if !$0 { newPlacement = nil } })) {
            if let id = newPlacement { QuickNotePlacementView(store: store, bookID: bookID, pageID: pageID, noteID: id) }
        }
    }
}

struct StickyNoteLayers: View {
    @ObservedObject var store: NotebookStore
    let bookID: UUID
    let pageID: UUID
    let note: PlacedQuickNote
    let editWriting: () -> Void
    let delete: () -> Void

    var body: some View {
        Section {
            HStack {
                Button(action: editWriting) { Label("Writing", systemImage: "pencil") }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Edit writing on " + note.title)
                    .accessibilityIdentifier("sticky-writing-edit-" + note.id.uuidString)
                Spacer()
                visibilityButton("writing", visible: note.showsWriting) {
                    store.updatePlacement(bookID: bookID, pageID: pageID, noteID: note.id) { $0.showsWriting.toggle() }
                }
            }
            HStack {
                Label("Paper", systemImage: "square")
                Spacer()
                visibilityButton("paper", visible: note.showsPaper) {
                    store.updatePlacement(bookID: bookID, pageID: pageID, noteID: note.id) { $0.showsPaper.toggle() }
                }
            }
            Button("Delete sticky note", role: .destructive, action: delete)
                .accessibilityIdentifier("sticky-delete-" + note.id.uuidString)
        } header: {
            Label(note.title, systemImage: "note.text")
        }
    }

    private func visibilityButton(_ part: String, visible: Bool, toggle: @escaping () -> Void) -> some View {
        Button(action: toggle) {
            Image(systemName: visible ? "eye" : "eye.slash").frame(minWidth: 44, minHeight: 44)
        }
        .buttonStyle(.borderless)
        .accessibilityLabel((visible ? "Hide " : "Show ") + part + " on " + note.title)
        .accessibilityValue(visible ? "Visible" : "Hidden")
        .accessibilityIdentifier("sticky-" + part + "-" + note.id.uuidString)
    }
}

struct QuickNotePlacementView: View {
    @ObservedObject var store: NotebookStore
    let bookID: UUID
    let pageID: UUID
    let noteID: UUID
    @Environment(\.dismiss) private var dismiss
    @GestureState private var drag = CGSize.zero
    @State private var editing = false
    @State private var deleting = false
    @State private var resizing: UUID?
    private var page: NotePage? { store.pageContent(bookID: bookID, pageID: pageID) }
    private var note: PlacedQuickNote? { page?.quickNotes?.first { $0.id == noteID } }
    var body: some View {
        VStack(spacing: 16) {
            PlacementHistoryControls(store: store, bookID: bookID, pageID: pageID)
                .disabled(resizing != nil || drag != .zero)
            if let note, let page {
                HStack {
                    Image(uiImage: PageRenderer.placedImage(note, assets: store.assets, warm: store.library.preferences.warmPaper))
                        .resizable().scaledToFit().frame(width: 44, height: 44).accessibilityHidden(true)
                    Text("Drag your note into place.").font(.subheadline)
                }
                GeometryReader { geometry in
                    let zoom = page.canvas.fitScale(in: geometry.size)
                    let width = page.canvas.size.width * zoom, height = page.canvas.size.height * zoom
                    let translation = zoom > 0 ? CGSize(width: drag.width / zoom, height: drag.height / zoom) : .zero
                    let preview = page.movingPlacementForPreview(noteID, by: translation)
                    let displayedNote = preview.quickNotes?.first { $0.id == noteID } ?? note
                    let noteWidth = displayedNote.frame.width * zoom, noteHeight = displayedNote.frame.height * zoom
                    let hitWidth = max(44, noteWidth), hitHeight = max(44, noteHeight)
                    ZStack(alignment: .topLeading) {
                        PlacementPagePreview(page: preview, assets: store.assets, warm: store.library.preferences.warmPaper)
                            .frame(width: width, height: height)
                        Rectangle().fill(.clear)
                            .frame(width: hitWidth, height: hitHeight)
                            .contentShape(Rectangle())
                            .overlay {
                                Rectangle().stroke(Palette.accent, style: StrokeStyle(lineWidth: 2, dash: [5, 3]))
                                    .frame(width: noteWidth, height: noteHeight)
                            }
                            .offset(x: displayedNote.x * zoom - (hitWidth - noteWidth) / 2,
                                    y: displayedNote.y * zoom - (hitHeight - noteHeight) / 2)
                            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global).updating($drag) { value, state, _ in state = value.translation }.onEnded { value in
                                guard zoom > 0 else { return }
                                move(x: note.x + value.translation.width / zoom, y: note.y + value.translation.height / zoom, scale: note.scale)
                            })
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("Move quick note")
                            .accessibilityIdentifier("placement-drag-target")
                            .accessibilityValue("X \(Int(displayedNote.x)), Y \(Int(displayedNote.y))")
                            .accessibilityAction(named: "Move left") { move(x: note.x - 24, y: note.y, scale: note.scale) }
                            .accessibilityAction(named: "Move right") { move(x: note.x + 24, y: note.y, scale: note.scale) }
                            .accessibilityAction(named: "Move up") { move(x: note.x, y: note.y - 24, scale: note.scale) }
                            .accessibilityAction(named: "Move down") { move(x: note.x, y: note.y + 24, scale: note.scale) }
                    }.frame(width: width, height: height).clipped().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                HStack {
                    Text("Size").font(.caption)
                    Slider(value: Binding(get: { note.scale }, set: { value in move(x: note.x, y: note.y, scale: value, group: resizing) }),
                           in: note.scaleRange(in: page.canvas.size),
                           onEditingChanged: { resizing = $0 ? UUID() : nil }).accessibilityLabel("Quick note size")
                    Text("\(Int(note.scale * 100))%").font(.caption.monospacedDigit()).frame(width: 40)
                }
                HStack {
                    Button("Fit to writing", systemImage: "crop") {
                        if !store.fitPlacementToWriting(bookID: bookID, pageID: pageID, noteID: noteID) {
                            store.error = "Add some visible writing before fitting this note."
                        }
                    }
                    Spacer()
                    Button("Full page", systemImage: "doc") {
                        store.useFullNotePage(bookID: bookID, pageID: pageID, noteID: noteID)
                    }.disabled(note.crop == nil)
                }.buttonStyle(.bordered).font(.caption).disabled(resizing != nil || drag != .zero)
                Toggle("Show note paper", isOn: Binding(get: { note.showsPaper }, set: { value in update { $0.showsPaper = value } }))
                HStack {
                    Button("Edit note", systemImage: "pencil.tip") { editing = true }.buttonStyle(.borderedProminent)
                    Spacer()
                    Button("Remove", role: .destructive) { deleting = true }.buttonStyle(.bordered)
                }
            } else {
                ContentUnavailableView("Quick note unavailable", systemImage: "note.text")
            }
        }.padding(20).background(Palette.desk).navigationTitle(note?.title ?? "Quick note")
            .sheet(isPresented: $editing, onDismiss: {
                if note?.crop != nil { store.fitPlacementToWriting(bookID: bookID, pageID: pageID, noteID: noteID) }
            }) {
                NavigationStack { PlacedQuickNoteEditor(store: store, bookID: bookID, pageID: pageID, noteID: noteID) }
            }
            .confirmationDialog("Remove this copy from the page? The original quick note stays in your library.", isPresented: $deleting, titleVisibility: .visible) {
                Button("Remove copy", role: .destructive) {
                    store.removePlacedNote(bookID: bookID, pageID: pageID, noteID: noteID)
                    store.saveNow(); dismiss()
                }
            }
            .onDisappear { store.saveNow() }
    }
    private func update(_ change: (inout PlacedQuickNote) -> Void) { store.updatePlacement(bookID: bookID, pageID: pageID, noteID: noteID, change) }
    private func move(x: Double, y: Double, scale: Double, group: UUID? = nil) {
        guard let page else { return }
        store.updatePlacement(bookID: bookID, pageID: pageID, noteID: noteID, coalescingID: group) {
            $0.setGeometry(x: x, y: y, scale: scale, in: page.canvas.size)
        }
    }
}

struct PlacementHistoryControls: View {
    @ObservedObject var store: NotebookStore
    let bookID: UUID
    let pageID: UUID
    @State private var failure: String?
    var body: some View {
        HStack {
            Button { apply(undo: true) } label: { Label("Undo", systemImage: "arrow.uturn.backward") }
                .disabled(store.placementAction(bookID: bookID, pageID: pageID, undo: true) == nil)
                .accessibilityLabel("Undo placement")
                .accessibilityValue(store.placementAction(bookID: bookID, pageID: pageID, undo: true) ?? "Unavailable")
            Spacer()
            Button { apply(undo: false) } label: { Label("Redo", systemImage: "arrow.uturn.forward") }
                .disabled(store.placementAction(bookID: bookID, pageID: pageID, undo: false) == nil)
                .accessibilityLabel("Redo placement")
                .accessibilityValue(store.placementAction(bookID: bookID, pageID: pageID, undo: false) ?? "Unavailable")
        }.buttonStyle(.bordered)
            .alert("Placement unchanged", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
                Button("OK", role: .cancel) { failure = nil }
            } message: { Text(failure ?? "") }
    }
    private func apply(undo: Bool) {
        do { try store.applyPlacementHistory(bookID: bookID, pageID: pageID, undo: undo) }
        catch { failure = error.localizedDescription }
    }
}

/// A separate PencilKit session prevents a placed note from stealing its parent's
/// canvas/undo target. The grouped copy is edited in its original coordinates.
struct PlacedQuickNoteEditor: View {
    @ObservedObject var store: NotebookStore
    let bookID: UUID
    let pageID: UUID
    let noteID: UUID
    @StateObject private var session = WritingSession()
    @State private var hostID = UUID()
    @State private var typing = false
    @State private var showSizeControls = false
    @Environment(\.dismiss) private var dismiss
    private var content: NotePage? { store.pageContent(bookID: bookID, pageID: pageID, placementID: noteID) }
    var body: some View {
            VStack(spacing: 0) {
                NotebookPageView(store: store, session: session, bookID: bookID, pageID: pageID, hostID: hostID, placementID: noteID)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        Menu {
                            ForEach(InkTool.allCases) { tool in Button(tool.title) { session.tool = tool } }
                        } label: { Label { Text(session.tool.title) } icon: { session.tool.nibIcon(size: 23) } }
                        Menu {
                            ForEach(Array(Palette.colors.enumerated()), id: \.element) { index, color in
                                Button(["Black", "Gray", "White", "Blue", "Red", "Green", "Yellow", "Teal", "Purple"][index]) { session.color = color }
                            }
                        } label: { Circle().fill(Color(hex: session.color)).frame(width: 24, height: 24) }.accessibilityLabel("Ink color")
                        if session.tool != .lasso {
                            Button(session.widthDescription) { showSizeControls = true }
                                .accessibilityLabel("Stroke size")
                                .popover(isPresented: $showSizeControls) {
                                    ToolWidthControl(session: session).padding().frame(width: 280)
                                        .presentationCompactAdaptation(.popover)
                                }
                        }
                        Button("Undo", systemImage: "arrow.uturn.backward") { session.undo() }.labelStyle(.iconOnly)
                            .disabled(!session.canUndo)
                        Button("Redo", systemImage: "arrow.uturn.forward") { session.redo() }.labelStyle(.iconOnly)
                            .disabled(!session.canRedo)
                        Menu {
                            ForEach(content?.layers ?? []) { layer in
                                Menu(layer.name + (layer.visible ? "" : " (hidden)") + (layer.locked ? " (locked)" : "")) {
                                    Button("Write on this layer") { session.select(layer) }
                                    Button(layer.visible ? "Hide layer" : "Show layer") { editLayer(layer.id) { $0.visible.toggle() } }
                                    Button(layer.locked ? "Unlock layer" : "Lock layer") { editLayer(layer.id) { $0.locked.toggle() } }
                                }
                            }
                            Button("Add ink layer") {
                                let layer = InkLayer(name: "Ink \((content?.layers.count ?? 0) + 1)")
                                edit { $0.layers.append(layer) }; session.select(layer)
                            }
                        } label: { Label("Layers", systemImage: "square.3.layers.3d") }
                    }.padding(14).buttonStyle(.bordered).disabled(session.isWriting)
                }.background(.regularMaterial)
            }.navigationTitle("Edit placed note").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Text", systemImage: "textformat") { typing = true }
                            .accessibilityIdentifier("placed-note-show-text").disabled(session.isWriting)
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { store.saveNow(); dismiss() }.disabled(session.isWriting)
                            .accessibilityIdentifier("placed-note-done")
                    }
                }
                .onAppear { session.connectToolSettings(store); session.activePageID = content?.id; session.activeHostID = hostID; if let content { session.activateLayer(in: content) } }
                .onChange(of: store.library.preferences.toolWidths) { _, values in session.refreshToolSettings(values) }
                .onChange(of: store.library.preferences.toolWidthPresets) { _, values in session.refreshWidthPresets(values) }
                .onChange(of: store.library.preferences.toolDensities) { _, values in session.refreshDensitySettings(values) }
                .onDisappear { store.saveNow(); store.scheduleRecognition(bookID: bookID, pageID: pageID) }
                .navigationDestination(isPresented: $typing) {
                        TextEditor(text: Binding(get: { content?.text ?? "" }, set: { value in edit { $0.text = value } })).padding().accessibilityIdentifier("placed-note-text")
                            .navigationTitle("Typed notes")
                            .toolbar { Button("Done") { typing = false }.accessibilityIdentifier("placed-note-text-done") }
                }
    }
    private func edit(_ change: (inout NotePage) -> Void) {
        store.editContent(bookID: bookID, pageID: pageID, placementID: noteID) { content in
            change(&content); content.inkRevision += 1; content.recognizedText = ""
        }
    }
    private func editLayer(_ id: UUID, _ change: (inout InkLayer) -> Void) {
        edit { page in if let index = page.layers.firstIndex(where: { $0.id == id }) { change(&page.layers[index]) } }
    }
}
