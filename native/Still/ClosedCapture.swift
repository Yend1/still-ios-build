import SwiftUI

/// Only posture edges request navigation. The most recent posture wins while
/// a stroke, modal or save is finishing; unavailable data never means "open".
struct ClosedCaptureFlow {
    enum Request: Equatable { case capture, returnToNotebook }
    let returnsWhenOpened: Bool
    private(set) var pending: Request?
    private(set) var lastStatus: NotebookFoldIntent.Status?
    private var returned = false

    mutating func receive(_ status: NotebookFoldIntent.Status) {
        guard status != .unavailable, !returned else { return }
        let previous = lastStatus; lastStatus = status
        if returnsWhenOpened {
            pending = status == .closed ? nil : .returnToNotebook
        } else if status == .closed {
            if previous != .closed { pending = .capture }
        } else { pending = nil }
    }
    mutating func finish() {
        if pending == .returnToNotebook { returned = true }
        pending = nil
    }
}

private struct AutomaticCaptureAllowedKey: EnvironmentKey { static let defaultValue = true }
extension EnvironmentValues {
    var automaticCaptureAllowed: Bool {
        get { self[AutomaticCaptureAllowedKey.self] }
        set { self[AutomaticCaptureAllowedKey.self] = newValue }
    }
}

enum ClosedCaptureError: LocalizedError {
    case saveFailed, changedCard
    var errorDescription: String? {
        switch self {
        case .saveFailed:
            return "The page could not be saved, so Still kept your current view open. Export a backup and check the available storage before switching."
        case .changedCard:
            return "This sticky note has already been replaced."
        }
    }
}

enum StickyPaper {
    // Paper bounds measured on the Duo cover, excluding tape and shadow.
    static let coverAspectRatio: CGFloat = 720.0 / 752.0
    // The 44-point tool button spans about 83 pixels in the reference capture.
    static let writingWidth: CGFloat = 382
    static let writingHeight = writingWidth / coverAspectRatio

    static func writingSize(ratio: CGFloat, available: CGSize) -> CGSize {
        let width = min(writingWidth, writingHeight * ratio, available.width, available.height * ratio)
        return CGSize(width: width, height: width / ratio)
    }
    static let colors = ["#FFF29A", "#FFAEBD", "#BEEB98", "#A8DFF2", "#FFCB92", "#D9BBF3"]
}

enum StickyPadFormat: String, CaseIterable, Identifiable {
    case square, list, wide
    var id: Self { self }
    var label: String { rawValue.capitalized }
    var stock: String {
        switch self {
        case .square: return "#F7E593"
        case .list: return "#C2D29F"
        case .wide: return "#F0C49C"
        }
    }
    var size: CGSize {
        switch self {
        case .square: return CGSize(width: StickyPaper.writingWidth, height: StickyPaper.writingHeight)
        case .list: return CGSize(width: 168, height: StickyPaper.writingHeight)
        case .wide: return CGSize(width: StickyPaper.writingWidth, height: 163)
        }
    }
    var geometry: PageGeometry {
        PageGeometry(width: 768, height: 768 * Double(size.height / size.width))
    }
}

struct OpenStickyDeskLayout {
    let landscape: Bool
    let margin, gap, topHeight, writingColumn, shelfHeight: CGFloat
    init(size: CGSize, labelHeight: CGFloat) {
        landscape = size.width > size.height
        margin = min(31, max(12, size.width * 0.04))
        gap = min(28, max(10, size.width * 0.032))
        let inner = max(1, size.width - 2 * margin)
        let column = landscape ? inner * 0.52 : StickyPaper.writingWidth
        writingColumn = max(1, min(max(StickyPaper.writingWidth, column), inner - gap - min(140, inner * 0.27)))
        let usable = max(1, size.height - 40 - gap)
        shelfHeight = min(labelHeight + 148, max(labelHeight + 48, usable - StickyPaper.writingHeight))
        topHeight = max(1, usable - shelfHeight)
    }
}

enum ClosedStickySlot: String, CaseIterable {
    case top, bottom
    var other: Self { self == .top ? .bottom : .top }
}

struct ClosedStickySlots: Codable, Equatable {
    var top: UUID?
    var bottom: UUID?
    var mostRecent: UUID? = nil
    init(top: UUID? = nil, bottom: UUID? = nil) {
        self.top = top
        self.bottom = bottom
    }
    private enum CodingKeys: String, CodingKey { case top, bottom, mostRecent }
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        top = try? values.decode(UUID.self, forKey: .top)
        bottom = try? values.decode(UUID.self, forKey: .bottom)
        mostRecent = try? values.decode(UUID.self, forKey: .mostRecent)
    }
    subscript(slot: ClosedStickySlot) -> UUID? {
        get { slot == .top ? top : bottom }
        set {
            if slot == .top { top = newValue } else { bottom = newValue }
        }
    }
}

private struct StickyWritingPaperFit: ViewModifier {
    let ratio: CGFloat
    func body(content: Content) -> some View {
        // Keep the same editor identity across rotation, including for older portrait notes.
        GeometryReader { proxy in
            let available = proxy.size
            let paper = StickyPaper.writingSize(ratio: ratio, available: available)
            content.frame(width: paper.width, height: paper.height)
                .position(x: available.width / 2, y: available.height / 2)
        }
    }
}

struct StickyEditorBusyKey: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = nextValue() || value }
}

struct EditorToolsLayout {
    let travel: CGSize
    let button: CGPoint
    let palette: CGRect
    var toggle: CGRect { CGRect(x: button.x - 24, y: button.y - 24, width: 48, height: 48) }

    init(size: CGSize, x: CGFloat, y: CGFloat, drag: CGSize, paletteHeight: CGFloat) {
        let inset: CGFloat = 24
        let travel = CGSize(width: max(1, size.width - 2 * inset), height: max(1, size.height - 2 * inset))
        self.travel = travel
        let point = CGPoint(x: inset + min(travel.width, max(0, x * travel.width + drag.width)),
                            y: inset + min(travel.height, max(0, y * travel.height + drag.height)))
        button = point
        let width = min(440, max(1, size.width - 24))
        let y = point.y < size.height / 2 ? point.y + 30 : point.y - paletteHeight - 30
        palette = CGRect(x: max(12, min(point.x - 22, size.width - width - 12)),
                         y: max(12, min(y, size.height - paletteHeight - 12)), width: width, height: paletteHeight)
    }
}

private struct StickyDeskSizeKey: EnvironmentKey {
    static var defaultValue: CGSize? { nil }
}

extension EnvironmentValues {
    var stickyDeskSize: CGSize? {
        get { self[StickyDeskSizeKey.self] }
        set { self[StickyDeskSizeKey.self] = newValue }
    }
}

// The editor owns these controls. Display them above the desk, outside the paper's clip and peel.
struct StickyDeskToolsKey: PreferenceKey {
    static var defaultValue: AnyView? { nil }
    static func reduce(value: inout AnyView?, nextValue: () -> AnyView?) {
        if let tools = nextValue() { value = tools }
    }
}

struct ClosedStickyStack: View {
    @ObservedObject var store: NotebookStore
    var returnsOnUnfold = true
    var returnPosture: ((NotebookFoldIntent.Status, Double?) -> Void)? = nil
    var closeToLibrary: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @Environment(\.automaticCaptureAllowed) private var automaticCaptureAllowed
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var initialPosture: NotebookFoldIntent.Status? = nil
    @State private var livePosture: NotebookFoldIntent.Status?
    @State private var returning = ClosedCaptureFlow(returnsWhenOpened: true)
    @State private var lastDegrees: Double?
    @State private var editorsBusy = false
    @State private var voicePresented = false
    @ScaledMetric(relativeTo: .subheadline) private var shelfLabelHeight: CGFloat = 21

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            Group {
                if !returnsOnUnfold && (livePosture ?? initialPosture) != .closed {
                    openDesk(size: size)
                } else {
                    coverDesk(size: size)
                }
            }
            .frame(width: size.width, height: size.height)
            .environment(\.stickyDeskSize, size)
            .coordinateSpace(name: "sticky-desk")
            .overlayPreferenceValue(StickyDeskToolsKey.self) { tools in tools }
        }
        .ignoresSafeArea(.container, edges: .horizontal)
        .background(Color(hex: "#EAE5DD").ignoresSafeArea())
        .statusBarHidden()
        .fullScreenCover(isPresented: $voicePresented, onDismiss: { finishReturnIfReady(busy: editorsBusy) }) {
            VoiceNotes(initiallyClosed: (livePosture ?? initialPosture) == .closed || returnsOnUnfold, haptics: store.library.preferences.haptics)
        }
        .onPreferenceChange(StickyEditorBusyKey.self) { busy in
            editorsBusy = busy
            finishReturnIfReady(busy: busy)
        }
        .modifier(NotebookHingeObserver { status, degrees in
            if status != .unavailable {
                if livePosture != status { livePosture = status }
                lastDegrees = degrees
            }
            if returnsOnUnfold {
                returning.receive(status)
                finishReturnIfReady(busy: editorsBusy)
            }
        })
        .onChange(of: automaticCaptureAllowed) { _, _ in finishReturnIfReady(busy: editorsBusy) }
    }

    private func openDesk(size: CGSize) -> some View {
        let layout = OpenStickyDeskLayout(size: size, labelHeight: shelfLabelHeight)
        return VStack(spacing: layout.gap) {
            HStack(spacing: layout.gap) {
                activeCard(coverHeight: size.height)
                    .frame(width: layout.writingColumn)
                    .zIndex(1)
                paperPads(landscape: layout.landscape, height: layout.topHeight)
                    .disabled(editorsBusy)
            }
            .frame(height: layout.topHeight)
            recentShelf(store.recentClosedNotes, width: size.width - 2 * layout.margin,
                        height: layout.shelfHeight, vertical: false, openDesk: true)
                .frame(height: layout.shelfHeight, alignment: .top)
        }
        .padding(.horizontal, layout.margin)
        .padding(.top, 22).padding(.bottom, 18)
    }

    private func paperPads(landscape: Bool, height: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            shelfHeading("Paper")
            GeometryReader { proxy in
                let width = proxy.size.width
                let room = max(32, (height - shelfLabelHeight - 16) / (landscape ? 2 : 3) - 37)
                VStack(spacing: min(20, max(5, height * 0.026))) {
                    let top = landscape ? AnyLayout(HStackLayout(spacing: 8)) : AnyLayout(VStackLayout(spacing: 12))
                    top {
                        padButton(.square, width: width / (landscape ? 2.2 : 1), height: room)
                        padButton(.list, width: width / (landscape ? 2.2 : 1), height: room)
                    }
                    padButton(.wide, width: width, height: room)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func padButton(_ format: StickyPadFormat, width: CGFloat, height: CGFloat) -> some View {
        let ratio = format.size.width / format.size.height
        let ideal: CGFloat = format == .wide ? 166 : (format == .list ? 54 : 98)
        let w = max(1, min(ideal, width - 6, height * ratio))
        let stock = Color(hex: format.stock)
        return Button {
            guard let current = store.library.closedStickySlots?.top, !editorsBusy else { return }
            do { _ = try store.takeStickyPad(format, expected: current) }
            catch { store.error = error.localizedDescription }
        } label: {
            VStack(spacing: 8) {
                ZStack {
                    ForEach(0..<4) { layer in
                        Rectangle().fill(stock).brightness(layer.isMultiple(of: 2) ? -0.12 : -0.04)
                            .offset(y: CGFloat(4 - layer))
                    }
                    Rectangle().fill(stock)
                        .overlay(Image("StickyPaperGrain").resizable(resizingMode: .tile).opacity(0.24).blendMode(.multiply))
                        .clipped()
                }
                .frame(width: w, height: w / ratio)
                .shadow(color: .brown.opacity(0.20), radius: 2, x: 1, y: 3)
                Text(format.label).font(.subheadline)
            }
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Take a " + format.rawValue + " note")
        .accessibilityIdentifier("sticky-pad-" + format.rawValue)
    }

    private func shelfHeading(_ title: String) -> some View {
        HStack(spacing: 8) {
            Text(title).font(.subheadline.weight(.medium)).foregroundStyle(Color(hex: "#534F48"))
                .accessibilityAddTraits(.isHeader)
            Rectangle().fill(Color.black.opacity(0.17)).frame(height: 0.5)
        }
        .frame(minHeight: shelfLabelHeight)
    }

    private func coverDesk(size: CGSize) -> some View {
        let inset = min(20, max(10, size.width * 0.042))
        let compact = size.width > size.height
        let topInset: CGFloat = 22
        let bottomInset: CGFloat = compact ? 12 : 8
        let contentHeight = max(1, size.height - topInset - bottomInset)
        let innerWidth = max(1, size.width - 2 * inset)
        let horizontalGap = inset * 1.3
        let spareWidth = innerWidth - horizontalGap - StickyPaper.writingWidth
        let shelfWidth = compact ? min(size.width * 0.34, size.height * 0.80, max(44, spareWidth)) : innerWidth
        let recent = store.recentClosedNotes
        let gap = max(14, min(28, size.height * 0.035))
        let shelfHeight = compact ? contentHeight : max(shelfLabelHeight + 38,
            min(shelfWidth * 0.47, size.height * 0.29, contentHeight - gap - StickyPaper.writingHeight))
        let heroHeight = max(1, contentHeight - gap - shelfHeight)
        // Both orientations keep the same editor instance, its selection and its Pencil session.
        let layout = compact ? AnyLayout(HStackLayout(spacing: horizontalGap)) : AnyLayout(VStackLayout(spacing: gap))
        return layout {
            activeCard(coverHeight: size.height)
                .frame(maxWidth: .infinity)
                .frame(height: compact ? contentHeight : heroHeight)
                .zIndex(1)
            recentShelf(recent, width: shelfWidth, height: shelfHeight, vertical: compact)
                .frame(width: compact ? shelfWidth : nil, height: shelfHeight, alignment: .top)
        }
        .padding(.horizontal, inset)
        .padding(.top, topInset)
        .padding(.bottom, bottomInset)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder private func activeCard(coverHeight: CGFloat) -> some View {
        if let id = store.library.closedStickySlots?.top, let book = store.notebook(id),
           book.kind == .quickNote, book.deletedAt == nil, !NotebookPIN.isLocked(id), !book.pages.isEmpty {
            let page = book.pages[min(max(0, book.lastPage), book.pages.count - 1)]
            ClosedStickyPeelCard(color: page.stickyColor ?? book.color, nextColor: store.nextClosedStickyColor(in: .top),
                                 coverHeight: coverHeight, haptics: store.library.preferences.haptics,
                                 archive: {
                do { _ = try store.advanceClosedSticky(.top, expected: id); return true }
                catch { store.error = error.localizedDescription; return false }
            }) { motion in
                EditorView(store: store, bookID: id, stickySlot: .top, stickyPeel: motion, closeToLibrary: closeToLibrary)
            }
            .modifier(StickyWritingPaperFit(ratio: page.geometry?.aspectRatio ?? (page.canAdoptViewport ? StickyPaper.coverAspectRatio : page.canvas.aspectRatio)))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .id(id)
            .transition(.identity)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Writing note")
            .accessibilityValue(book.title)
            .accessibilityIdentifier("closed-sticky-top")
        }
    }

    private func recentShelf(_ notes: [Notebook], width: CGFloat, height: CGFloat, vertical: Bool, openDesk: Bool = false) -> some View {
        let gap: CGFloat = 9
        // Allow for the heading, the padding around the tape and two inter-note gaps.
        let railItemHeight = max(1, (height - shelfLabelHeight - 10 - 10 - 24) / 3)
        let itemWidth = vertical ? min(width * 0.77, railItemHeight / 0.83) : max(1, (width - gap * 2) / 3)
        let itemHeight = vertical ? itemWidth * 0.83 : min(itemWidth * 1.18, max(1, height - shelfLabelHeight - 20))
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 4) {
                shelfHeading("Recent")
                Button { voicePresented = true } label: {
                    Image(systemName: "mic.fill").foregroundStyle(Palette.ink)
                        .frame(width: 32, height: 32).background(.white.opacity(0.75), in: Circle())
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel("Voice note").accessibilityIdentifier("sticky-voice-note")
                    .disabled(editorsBusy)
            }.frame(height: shelfLabelHeight)
            if notes.isEmpty {
                Text("Pull your note down to save it here.")
                    .font(.footnote).foregroundStyle(Color(hex: "#5E5951"))
                    .frame(maxWidth: .infinity, minHeight: min(itemHeight, 52), alignment: .leading)
            } else {
                if vertical {
                    GeometryReader { rail in
                        let inset: CGFloat = 7
                        let rowHeight = max(1, (rail.size.height - 2 * inset - 24) / 3)
                        ScrollView(.vertical) {
                            LazyVStack(spacing: 0) {
                                ForEach(stride(from: 0, to: notes.count, by: 3).map { $0 }, id: \.self) { start in
                                    VStack(spacing: 12) {
                                        ForEach(notes[start..<min(start + 3, notes.count)]) { note in
                                            recentButton(note, width: min(rail.size.width * 0.77, rowHeight / 0.83),
                                                         height: min(rowHeight, rail.size.width * 0.77 * 0.83))
                                        }
                                    }
                                    .padding(.vertical, inset)
                                    .frame(width: rail.size.width, height: rail.size.height, alignment: .top)
                                }
                            }
                        }
                        .scrollTargetBehavior(.paging)
                        .scrollIndicators(.hidden)
                        .disabled(editorsBusy)
                    }
                } else {
                    ScrollView(.horizontal) {
                        LazyHStack(spacing: gap) {
                            ForEach(notes) { note in
                                if openDesk, !note.pages.isEmpty {
                                    let page = note.pages[min(max(0, note.lastPage), note.pages.count - 1)]
                                    let column = min(140, width / 4)
                                    let ratio = page.canvas.aspectRatio
                                    let w = min(column, max(1, height - shelfLabelHeight - 28) * ratio)
                                    recentButton(note, width: w, height: w / ratio).frame(width: column)
                                } else {
                                    recentButton(note, width: itemWidth, height: itemHeight)
                                }
                            }
                        }
                        .padding(.vertical, 5)
                    }
                    .scrollIndicators(.hidden)
                    .frame(maxHeight: openDesk ? .infinity : itemHeight + 10)
                    .disabled(editorsBusy)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("closed-sticky-recents")
    }

    @ViewBuilder private func recentButton(_ note: Notebook, width: CGFloat, height: CGFloat) -> some View {
        if !note.pages.isEmpty {
            let page = note.pages[min(max(0, note.lastPage), note.pages.count - 1)]
            Button {
                guard !editorsBusy else { return }
                do {
                    try withAnimation(.easeOut(duration: reduceMotion ? 0.12 : 0.19)) {
                        try store.openRecentClosedNote(note.id)
                    }
                }
                catch { store.error = error.localizedDescription }
            } label: {
                ClosedStickyPaper(color: page.stickyColor ?? note.color, miniature: true) {
                    ClosedStickyThumbnail(page: page, stock: note.color, assets: store.assets, warm: store.library.preferences.warmPaper)
                }
                .frame(width: width, height: height)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(note.title)
            .accessibilityHint("Open this sticky note to write on it.")
            .accessibilityIdentifier("closed-recent-\(note.id.uuidString)")
        }
    }

    private func finishReturnIfReady(busy: Bool) {
        guard automaticCaptureAllowed, !busy, !voicePresented, returning.pending == .returnToNotebook else { return }
        store.flushNavigationEdits()
        if let status = returning.lastStatus { returnPosture?(status, lastDegrees) }
        returning.finish()
        if let closeToLibrary { closeToLibrary() } else { dismiss() }
    }
}

extension NotebookStore {
    var nextStickyColor: String { StickyPaper.colors[library.notebooks.filter { $0.kind == .quickNote }.count % StickyPaper.colors.count] }

    private func closedCard(_ id: UUID?, locked: Set<UUID>? = nil) -> Notebook? {
        guard let id, let note = notebook(id), note.kind == .quickNote, note.deletedAt == nil,
              !note.pages.isEmpty, !(locked?.contains(id) ?? NotebookPIN.isLocked(id)) else { return nil }
        return note
    }

    /// Geometry, a stock paper color and an empty PencilKit archive are also
    /// present on untouched cover notes. None of those requires a thumbnail.
    private func hasRecentContent(_ note: Notebook) -> Bool {
        if note.pages.count > 1 || note.favorite || !note.tags.isEmpty || !note.subtitle.isEmpty { return true }
        let prefix = "Quick note "
        if !note.title.hasPrefix(prefix) || Int(note.title.dropFirst(prefix.count)) == nil { return true }
        guard let page = note.pages.first else { return false }
        return hasRecentContent(page)
    }

    private func hasRecentContent(_ page: NotePage) -> Bool {
        if !page.text.isEmpty || !page.positionedText.isEmpty || !page.recognizedText.isEmpty || !(page.sourceText ?? "").isEmpty ||
            page.bookmarked || !page.tags.isEmpty || page.background != nil || page.imageBackground != nil || page.pdf != nil ||
            page.referenceArtwork != nil || !(page.quickNotes ?? []).isEmpty || !(page.pageLinks ?? []).isEmpty ||
            !(page.links ?? []).isEmpty { return true }
        return page.layers.contains { layer in
            !(layer.highlights?.isEmpty ?? true) || !(layer.fineliners?.isEmpty ?? true) ||
                !(layer.inkTypes?.isEmpty ?? layer.data.isEmpty)
        }
    }

    /// Assign stock to a pre-color quick note the first time it reaches the front.
    /// A populated page keeps its original template and all of its coordinates.
    @discardableResult private func prepareClosedPaper(in id: UUID) -> Bool {
        guard let index = library.notebooks.firstIndex(where: { $0.id == id }) else { return false }
        let note = library.notebooks[index]
        guard !note.pages.isEmpty else { return false }
        let page = min(max(0, note.lastPage), note.pages.count - 1)
        guard note.pages[page].stickyColor == nil else { return false }
        let stock = StickyPaper.colors.first { $0 == note.color.uppercased() } ?? StickyPaper.colors[0]
        library.notebooks[index].pages[page].stickyColor = stock
        if !hasRecentContent(note.pages[page]) { library.notebooks[index].pages[page].paper = .blank }
        return true
    }

    var recentClosedNotes: [Notebook] {
        let slots = library.closedStickySlots
        let candidates = library.notebooks.filter {
            $0.id != slots?.top && $0.kind == .quickNote && $0.deletedAt == nil &&
                !$0.pages.isEmpty && hasRecentContent($0)
        }
        guard !candidates.isEmpty, let locked = NotebookPIN.lockedNotebookIDs() else { return [] }
        let previous = slots?.mostRecent ?? slots?.bottom
        return candidates.filter { !locked.contains($0.id) }.sorted { lhs, rhs in
            if (lhs.id == previous) != (rhs.id == previous) { return lhs.id == previous }
            return max(lhs.modifiedAt, lhs.lastOpenedAt ?? .distantPast) > max(rhs.modifiedAt, rhs.lastOpenedAt ?? .distantPast)
        }
    }

    private func cardColor(_ id: UUID?) -> String? {
        guard let id, let book = notebook(id), !book.pages.isEmpty else { return nil }
        return book.pages[min(max(0, book.lastPage), book.pages.count - 1)].stickyColor
    }

    private func nextCardColor(for slot: ClosedStickySlot, in slots: ClosedStickySlots) -> String {
        let colors = StickyPaper.colors
        let previous = cardColor(slots[slot])?.uppercased()
        let start = previous.flatMap { colors.firstIndex(of: $0) }.map { $0 + 1 } ?? colors.firstIndex(of: nextStickyColor) ?? 0
        return colors[start % colors.count]
    }

    func nextClosedStickyColor(in slot: ClosedStickySlot) -> String {
        nextCardColor(for: slot, in: library.closedStickySlots ?? ClosedStickySlots())
    }

    func resumeClosedCapture(selecting selectedID: UUID? = nil) throws -> UUID {
        try requireWritableLibrary()
        var slots = library.closedStickySlots ?? ClosedStickySlots()
        guard let locked = NotebookPIN.lockedNotebookIDs() else { throw NotebookPIN.Failure.unavailable }
        if library.closedStickySlots == nil {
            // Older single-note libraries did not record which notebook was open.
            slots.top = library.notebooks.filter { $0.kind == .quickNote && $0.deletedAt == nil && !$0.pages.isEmpty && !locked.contains($0.id) }
                .max { $0.modifiedAt < $1.modifiedAt }?.id
        }
        if let bottom = slots.bottom, bottom != slots.top { slots.mostRecent = bottom }
        slots.bottom = nil
        if let selectedID {
            guard closedCard(selectedID, locked: locked) != nil else { throw ClosedCaptureError.changedCard }
            if slots.top != selectedID, let previous = closedCard(slots.top, locked: locked), hasRecentContent(previous) {
                slots.mostRecent = previous.id
            }
            slots.top = selectedID
            recordNotebookOpened(selectedID)
        }
        if closedCard(slots.top, locked: locked) == nil {
            slots.top = nil
            slots.top = createQuickNote(color: nextCardColor(for: .top, in: slots))
        }
        guard let top = slots.top else { throw ClosedCaptureError.saveFailed }
        let colored = prepareClosedPaper(in: top)
        if colored || slots != library.closedStickySlots {
            library.closedStickySlots = slots
            scheduleSave(immediately: true)
        }
        return top
    }

    @discardableResult func advanceClosedSticky(_ slot: ClosedStickySlot, expected: UUID) throws -> UUID {
        try requireWritableLibrary()
        guard slot == .top, let current = library.closedStickySlots?.top, current == expected, let old = closedCard(current) else {
            throw ClosedCaptureError.changedCard
        }
        let next = createQuickNote(color: nextClosedStickyColor(in: slot))
        if let geometry = old.pages[min(max(0, old.lastPage), old.pages.count - 1)].geometry,
           StickyPadFormat.allCases.contains(where: { $0.geometry == geometry }) {
            edit(next) { $0.pages[0].geometry = geometry }
        }
        if hasRecentContent(old) { library.closedStickySlots?.mostRecent = current }
        library.closedStickySlots?.top = next
        scheduleSave(immediately: true)
        return next
    }

    @discardableResult func takeStickyPad(_ format: StickyPadFormat, expected: UUID) throws -> UUID {
        try requireWritableLibrary()
        guard library.closedStickySlots?.top == expected, let current = closedCard(expected) else {
            throw ClosedCaptureError.changedCard
        }
        let id: UUID
        if hasRecentContent(current) {
            id = createQuickNote(color: format.stock)
            library.closedStickySlots?.mostRecent = expected
        } else {
            id = expected
        }
        edit(id) { note in
            note.color = format.stock
            note.pages[0].stickyColor = format.stock
            note.pages[0].geometry = format.geometry
            note.pages[0].sizing = .device
        }
        library.closedStickySlots?.top = id
        scheduleSave(immediately: true)
        return id
    }

    func openRecentClosedNote(_ id: UUID) throws {
        try requireWritableLibrary()
        guard let old = closedCard(library.closedStickySlots?.top) else { throw ClosedCaptureError.changedCard }
        if old.id == id { return }
        guard let next = closedCard(id), hasRecentContent(next) else { throw ClosedCaptureError.changedCard }
        library.closedStickySlots?.top = id
        if hasRecentContent(old) { library.closedStickySlots?.mostRecent = old.id }
        prepareClosedPaper(in: id)
        recordNotebookOpened(id)
        flushNavigationEdits()
    }
}
