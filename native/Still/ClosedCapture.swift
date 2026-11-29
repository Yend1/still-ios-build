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
    static let colors = ["#FFF29A", "#FFAEBD", "#BEEB98", "#A8DFF2", "#FFCB92", "#D9BBF3"]
}

enum ClosedStickySlot: String, CaseIterable {
    case top, bottom
    var other: Self { self == .top ? .bottom : .top }
}

struct ClosedStickySlots: Codable, Equatable {
    var top: UUID?
    var bottom: UUID?
    init(top: UUID? = nil, bottom: UUID? = nil) {
        self.top = top
        self.bottom = bottom
    }
    private enum CodingKeys: String, CodingKey { case top, bottom }
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        top = try? values.decode(UUID.self, forKey: .top)
        bottom = try? values.decode(UUID.self, forKey: .bottom)
    }
    subscript(slot: ClosedStickySlot) -> UUID? {
        get { slot == .top ? top : bottom }
        set {
            if slot == .top { top = newValue } else { bottom = newValue }
        }
    }
}

struct StickyEditorBusyKey: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = nextValue() || value }
}

struct ClosedStickyStack: View {
    @ObservedObject var store: NotebookStore
    var returnPosture: ((NotebookFoldIntent.Status, Double?) -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @Environment(\.automaticCaptureAllowed) private var automaticCaptureAllowed
    @State private var returning = ClosedCaptureFlow(returnsWhenOpened: true)
    @State private var lastDegrees: Double?
    @State private var editorsBusy = false

    var body: some View {
        GeometryReader { geometry in
            VStack(spacing: 0) {
                card(.top, size: geometry.size)
                card(.bottom, size: geometry.size)
            }
        }
        .ignoresSafeArea(.container)
        .statusBarHidden()
        .onPreferenceChange(StickyEditorBusyKey.self) { busy in
            editorsBusy = busy
            finishReturnIfReady(busy: busy)
        }
        .modifier(NotebookHingeObserver { status, degrees in
            if status != .unavailable { lastDegrees = degrees }
            returning.receive(status)
            finishReturnIfReady(busy: editorsBusy)
        })
        .onChange(of: automaticCaptureAllowed) { _, _ in finishReturnIfReady(busy: editorsBusy) }
    }

    @ViewBuilder private func card(_ slot: ClosedStickySlot, size: CGSize) -> some View {
        if let id = store.library.closedStickySlots?[slot], let book = store.notebook(id) {
            EditorView(store: store, bookID: id, stickySlot: slot, pushSticky: {
                do { _ = try store.advanceClosedSticky(slot, expected: id) }
                catch { store.error = error.localizedDescription }
            })
            .id(id)
            .frame(width: size.width, height: size.height / 2)
            .clipped()
            .accessibilityElement(children: .contain)
            .accessibilityLabel(slot == .top ? "Top sticky note" : "Bottom sticky note")
            .accessibilityValue(book.title)
            .accessibilityIdentifier(slot == .top ? "closed-sticky-top" : "closed-sticky-bottom")
        }
    }

    private func finishReturnIfReady(busy: Bool) {
        guard automaticCaptureAllowed, !busy, returning.pending == .returnToNotebook else { return }
        guard store.saveNow() else { store.error = ClosedCaptureError.saveFailed.localizedDescription; return }
        if let status = returning.lastStatus { returnPosture?(status, lastDegrees) }
        returning.finish()
        dismiss()
    }
}

extension NotebookStore {
    var nextStickyColor: String { StickyPaper.colors[library.notebooks.filter { $0.kind == .quickNote }.count % StickyPaper.colors.count] }

    private func closedCard(_ id: UUID?) -> Notebook? {
        guard let id, let note = notebook(id), note.kind == .quickNote, note.deletedAt == nil,
              !note.pages.isEmpty, !NotebookPIN.isLocked(id) else { return nil }
        return note
    }

    private func cardColor(_ id: UUID?) -> String? {
        guard let id, let book = notebook(id), !book.pages.isEmpty else { return nil }
        return book.pages[min(max(0, book.lastPage), book.pages.count - 1)].stickyColor
    }

    private func nextCardColor(for slot: ClosedStickySlot, in slots: ClosedStickySlots) -> String {
        let colors = StickyPaper.colors
        let previous = cardColor(slots[slot])?.uppercased()
        let other = cardColor(slots[slot.other])?.uppercased()
        let start = previous.flatMap { colors.firstIndex(of: $0) }.map { $0 + 1 } ?? colors.firstIndex(of: nextStickyColor) ?? 0
        return (0..<colors.count).map { colors[(start + $0) % colors.count] }.first { $0 != previous && $0 != other } ?? colors[0]
    }

    func nextClosedStickyColor(in slot: ClosedStickySlot) -> String {
        nextCardColor(for: slot, in: library.closedStickySlots ?? ClosedStickySlots())
    }

    // Only a library that predates the two-card cover resumes its most recent
    // Quick Note. A missing saved slot gets a fresh card, never an archived one.
    func resumeClosedCapture() throws -> UUID {
        guard saveNow() else { throw ClosedCaptureError.saveFailed }
        let before = library
        var slots = library.closedStickySlots ?? ClosedStickySlots()
        if library.closedStickySlots == nil {
            slots.top = library.notebooks.filter { $0.kind == .quickNote && $0.deletedAt == nil && !$0.pages.isEmpty && !NotebookPIN.isLocked($0.id) }
                .max { $0.modifiedAt < $1.modifiedAt }?.id
        }
        if slots.top == slots.bottom { slots.bottom = nil }
        var changed = slots != library.closedStickySlots
        for slot in ClosedStickySlot.allCases {
            if let book = closedCard(slots[slot]) {
                let index = min(max(book.lastPage, 0), book.pages.count - 1)
                let color = book.pages[index].stickyColor
                if color == nil || (slot == .bottom && color?.uppercased() == cardColor(slots.top)?.uppercased()) {
                    let stock = slot == .top && color == nil && slots.bottom == nil ? StickyPaper.colors[0] : nextCardColor(for: slot, in: slots)
                    edit(book.id) {
                        $0.pages[index].stickyColor = stock
                        if color == nil { $0.pages[index].paper = .blank }
                    }
                    changed = true
                }
            } else {
                slots[slot] = createQuickNote(color: nextCardColor(for: slot, in: slots))
                changed = true
            }
        }
        guard let top = slots.top else { throw ClosedCaptureError.saveFailed }
        if changed {
            library.closedStickySlots = slots
            guard saveNow() else { library = before; throw ClosedCaptureError.saveFailed }
        }
        return top
    }

    @discardableResult func advanceClosedSticky(_ slot: ClosedStickySlot, expected: UUID) throws -> UUID {
        guard let current = library.closedStickySlots?[slot], current == expected, closedCard(current) != nil else {
            throw ClosedCaptureError.changedCard
        }
        guard saveNow() else { throw ClosedCaptureError.saveFailed }
        let before = library
        let next = createQuickNote(color: nextClosedStickyColor(in: slot))
        library.closedStickySlots?[slot] = next
        guard saveNow() else { library = before; throw ClosedCaptureError.saveFailed }
        return next
    }
}
