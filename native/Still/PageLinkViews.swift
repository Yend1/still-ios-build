import SwiftUI
import UIKit

struct PageLinkPlacement: Equatable {
    enum Action: Equatable {
        case add(targetBookID: UUID, targetPageID: UUID)
        case move(linkID: UUID)
    }

    let sourcePageID: UUID
    let action: Action

    func accepts(pageID: UUID) -> Bool {
        switch action {
        case .add: return true
        case .move: return pageID == sourcePageID
        }
    }

    @MainActor func commit(to store: NotebookStore, bookID: UUID, pageID: UUID, at point: CGPoint) -> Bool {
        guard accepts(pageID: pageID) else { return false }
        switch action {
        case let .add(targetBookID, targetPageID):
            return store.addPageLink(bookID: bookID, pageID: pageID, targetNotebookID: targetBookID,
                                     targetPageID: targetPageID, x: Double(point.x), y: Double(point.y)) != nil
        case let .move(linkID):
            return store.movePageLink(bookID: bookID, pageID: sourcePageID, linkID: linkID,
                                      x: Double(point.x), y: Double(point.y))
        }
    }
}

private extension NotebookStore {
    func pageLinkTitle(_ link: NotebookPageLink) -> String {
        guard let number = linkedPageNumber(link), let target = notebook(link.targetNotebookID) else { return "Page unavailable" }
        return "\(target.title) · p. \(number)"
    }
}

struct PageLinkPicker: View {
    @ObservedObject var store: NotebookStore
    let sourceBookID: UUID
    let sourcePageID: UUID
    let place: (PageLinkPlacement) -> Void
    @State private var query = ""

    var body: some View {
        List {
            let links = store.pageContent(bookID: sourceBookID, pageID: sourcePageID)?.pageLinks ?? []
            if !links.isEmpty {
                Section("On this page") {
                    ForEach(links) { link in
                        HStack {
                            Label(store.pageLinkTitle(link), systemImage: "link")
                            Spacer()
                            Menu {
                                Button("Move link", systemImage: "arrow.up.and.down.and.arrow.left.and.right") {
                                    place(.init(sourcePageID: sourcePageID, action: .move(linkID: link.id)))
                                }
                                Button("Remove link", systemImage: "trash", role: .destructive) {
                                    _ = store.removePageLink(bookID: sourceBookID, pageID: sourcePageID, linkID: link.id)
                                }
                            } label: { Image(systemName: "ellipsis.circle").frame(minWidth: 44, minHeight: 44) }
                            .accessibilityLabel("Options for " + store.pageLinkTitle(link))
                            .accessibilityIdentifier("page-link-options-" + link.id.uuidString)
                        }
                    }
                }
            }
            Section("Link to a notebook") {
                let books = store.library.notebooks.filter {
                    $0.deletedAt == nil && $0.kind != .quickNote &&
                        (query.isEmpty || $0.title.localizedCaseInsensitiveContains(query))
                }
                if books.isEmpty { Text("No matching notebooks").foregroundStyle(.secondary) }
                ForEach(books) { book in
                    NavigationLink {
                        List {
                            ForEach(Array(book.pages.enumerated()), id: \.element.id) { index, page in
                                let isSource = book.id == sourceBookID && page.id == sourcePageID
                                Button {
                                    place(.init(sourcePageID: sourcePageID, action: .add(targetBookID: book.id, targetPageID: page.id)))
                                } label: {
                                    HStack { Text(page.displayName(at: index)); Spacer(); if isSource { Text("Current page").foregroundStyle(.secondary) } }
                                }
                                .disabled(isSource)
                                .accessibilityIdentifier("link-page-" + page.id.uuidString)
                            }
                        }
                        .navigationTitle(book.title)
                    } label: { Label(book.title, systemImage: "book.closed") }
                    .accessibilityIdentifier("link-notebook-" + book.id.uuidString)
                }
            }
        }
        .searchable(text: $query, prompt: "Find a notebook")
    }
}

enum PageLinkGeometry {
    static func normalized(_ location: CGPoint, in bounds: CGRect) -> CGPoint? {
        guard bounds.width > 0, bounds.height > 0, bounds.contains(location) else { return nil }
        return CGPoint(x: (location.x - bounds.minX) / bounds.width, y: (location.y - bounds.minY) / bounds.height)
    }

    static func marker(center: CGPoint, canvas: CGSize, desiredSize: CGSize) -> CGRect {
        let width = min(canvas.width, desiredSize.width)
        let height = min(canvas.height, desiredSize.height)
        return CGRect(x: min(max(0, center.x * canvas.width - width / 2), canvas.width - width),
                      y: min(max(0, center.y * canvas.height - height / 2), canvas.height - height),
                      width: width, height: height)
    }
}

/// Each button only occupies its label. The surrounding page still belongs to
/// PencilKit and the scroll view in both reading and writing modes.
struct PageLinkMarkers: View {
    @ObservedObject var store: NotebookStore
    let page: NotePage
    let displayScale: CGFloat
    let follow: (NotebookPageLink) -> Void
    @ScaledMetric(relativeTo: .caption) private var fontSize: CGFloat = 13

    var body: some View {
        ForEach(page.pageLinks ?? []) { link in
            let title = store.pageLinkTitle(link)
            let unit = 1 / max(displayScale, 0.01)
            let textWidth = (title as NSString).size(withAttributes: [.font: UIFont.systemFont(ofSize: fontSize, weight: .medium)]).width
            let size = CGSize(width: min(188, ceil(textWidth) + fontSize + 26) * unit, height: max(44, fontSize + 16) * unit)
            let frame = PageLinkGeometry.marker(center: CGPoint(x: link.x, y: link.y), canvas: page.canvas.size, desiredSize: size)
            ZStack {
                HStack(spacing: 4 * unit) {
                    Image(systemName: "link")
                    Text(title).lineLimit(1).truncationMode(.middle)
                }
                .font(.system(size: fontSize * unit, weight: .medium))
                .foregroundStyle(Palette.ink)
                .padding(.horizontal, 7 * unit)
                .padding(.vertical, 4 * unit)
                .background(Palette.paper, in: Capsule())
                .overlay { Capsule().strokeBorder(Palette.muted, lineWidth: unit) }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                PageLinkActivation(title: title, id: link.id) { follow(link) }
            }
            .frame(width: frame.width, height: frame.height)
            .position(x: frame.midX, y: frame.midY)
        }
    }
}

/// A UIControl is excluded by the notebook's edge-turn recognizer. Only a
/// direct finger tap or an explicit accessibility activation follows a link.
struct PageLinkActivation: UIViewRepresentable {
    let title: String
    let id: UUID
    let follow: () -> Void
    func makeUIView(context: Context) -> Control { Control() }
    func updateUIView(_ view: Control, context: Context) {
        view.follow = follow
        view.accessibilityLabel = "Open " + title
        view.accessibilityIdentifier = "page-link-" + id.uuidString
    }

    final class Control: UIControl {
        var follow: (() -> Void)?
        init() {
            super.init(frame: .zero)
            let tap = UITapGestureRecognizer(target: self, action: #selector(activate))
            tap.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
            addGestureRecognizer(tap)
            isAccessibilityElement = true
            accessibilityTraits = [.button, .link]
        }
        required init?(coder: NSCoder) { fatalError("Programmatic page link") }
        override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
            if event?.allTouches?.contains(where: { $0.type == .pencil }) == true { return false }
            return super.point(inside: point, with: event)
        }
        @objc private func activate() { follow?() }
        override func accessibilityActivate() -> Bool {
            guard let follow else { return false }
            follow()
            return true
        }
    }
}

struct PageLinkPlacementSurface: UIViewRepresentable {
    let activeLeaf: Bool
    let pageID: UUID
    var attachment = false
    var transcript = false
    let place: (CGPoint) -> Void
    func makeUIView(context: Context) -> Surface { Surface() }
    func updateUIView(_ view: Surface, context: Context) {
        view.place = place
        view.accessibilityIdentifier = activeLeaf ? "page-link-placement" : "page-link-placement-" + pageID.uuidString
        if attachment {
            view.accessibilityIdentifier = "attachment-placement"
            view.accessibilityLabel = "Place attachment"
            view.accessibilityHint = "Places the file at the selected location."
        }
        if transcript {
            view.accessibilityIdentifier = "transcript-placement-" + pageID.uuidString
            view.accessibilityLabel = "Place transcript"
            view.accessibilityHint = "Places editable text on the visible page."
        }
    }

    final class Surface: UIView {
        var place: ((CGPoint) -> Void)?
        init() {
            super.init(frame: .zero)
            let tap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
            tap.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue), NSNumber(value: UITouch.TouchType.pencil.rawValue)]
            addGestureRecognizer(tap)
            isAccessibilityElement = true
            accessibilityTraits = .button
            accessibilityLabel = "Place page link"
            accessibilityHint = "Places the link in the center of the visible page."
        }
        required init?(coder: NSCoder) { fatalError("Programmatic link placement") }

        @discardableResult private func select(_ point: CGPoint) -> Bool {
            guard let location = PageLinkGeometry.normalized(point, in: bounds), let place else { return false }
            place(location)
            return true
        }
        @objc private func tapped(_ gesture: UITapGestureRecognizer) { select(gesture.location(in: self)) }

        override func accessibilityActivate() -> Bool {
            guard let window else { return false }
            var visible = bounds.intersection(convert(window.bounds, from: window))
            var ancestor = superview
            while let view = ancestor {
                if view.clipsToBounds { visible = visible.intersection(convert(view.bounds, from: view)) }
                ancestor = view.superview
            }
            guard !visible.isNull, !visible.isEmpty else { return false }
            return select(CGPoint(x: visible.midX, y: visible.midY))
        }
    }
}
