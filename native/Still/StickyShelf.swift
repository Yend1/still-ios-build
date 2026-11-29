import SwiftUI
import UIKit

struct StickyShelfSource: Equatable {
    let notebookID: UUID
    let pageID: UUID
}

enum StickyShelfState: Equatable {
    case closed, browsing, positioning(StickyShelfSource)
    var isOpen: Bool { self != .closed }
    var selected: StickyShelfSource? {
        if case let .positioning(source) = self { return source }
        return nil
    }
}

struct StickyShelf: View {
    @ObservedObject var store: NotebookStore
    @ObservedObject var session: WritingSession
    @State private var dragging = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(session.stickyShelf.selected == nil ? "Sticky notes" : "Tap the page to place the note")
                    .font(.headline)
                Spacer()
                Button("Cancel") { session.stickyShelf = .closed }
                    .accessibilityIdentifier("sticky-shelf-cancel")
            }
            if session.stickyShelf.selected == nil {
                let books = store.library.notebooks
                    .filter { $0.kind == .quickNote && $0.deletedAt == nil && !NotebookPIN.isLocked($0.id) }
                    .sorted { $0.modifiedAt > $1.modifiedAt }
                if books.isEmpty {
                    Text("No sticky notes available.").foregroundStyle(.secondary)
                } else {
                    ScrollView(.horizontal) {
                        LazyHStack(spacing: 12) {
                            ForEach(books) { book in
                                ForEach(Array(book.pages.enumerated()), id: \.element.id) { index, page in
                                    let source = StickyShelfSource(notebookID: book.id, pageID: page.id)
                                    let title = book.pages.count == 1 ? book.title : "\(book.title), page \(index + 1)"
                                    VStack(spacing: 3) {
                                        StickyShelfThumbnail(page: page, assets: store.assets, warm: store.library.preferences.warmPaper, title: title, source: source,
                                            select: { session.stickyShelf = .positioning(source) },
                                            setDragging: { dragging = $0 })
                                            .frame(width: 86, height: 72)
                                        Text(title).font(.caption).lineLimit(1).accessibilityHidden(true)
                                    }.frame(width: 92)
                                }
                            }
                        }
                    }
                    Text("Drag a note onto the page, or tap a note to choose a spot.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .padding(12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        .padding(.horizontal, 8)
        .padding(.bottom, 4)
        // Leave the source mounted until UIKit finishes its drag. A hidden shelf
        // exposes the bottom of the notebook as a destination, too.
        .opacity(dragging ? 0 : 1)
        .allowsHitTesting(!dragging)
    }
}

private struct StickyShelfThumbnail: UIViewRepresentable {
    let page: NotePage
    let assets: URL
    let warm: Bool
    let title: String
    let source: StickyShelfSource
    let select: () -> Void
    let setDragging: (Bool) -> Void

    func makeUIView(context: Context) -> Thumbnail { Thumbnail() }
    func updateUIView(_ view: Thumbnail, context: Context) {
        view.select = select
        view.setDragging = setDragging
        view.source = source
        view.accessibilityLabel = title
        view.accessibilityIdentifier = "sticky-shelf-note-\(source.pageID.uuidString)"
        if view.renderedPage != page || view.renderedWarm != warm {
            let scale = page.canvas.fitScale(in: CGSize(width: 172, height: 144))
            let size = CGSize(width: page.canvas.size.width * scale, height: page.canvas.size.height * scale)
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            view.imageView.image = UIGraphicsImageRenderer(size: size, format: format).image { renderer in
                renderer.cgContext.scaleBy(x: scale, y: scale)
                PageRenderer.draw(page: page, assets: assets, in: renderer.cgContext, warm: warm)
            }
            view.renderedWarm = warm
            view.renderedPage = page
        }
    }

    final class Thumbnail: UIView, UIDragInteractionDelegate {
        let imageView = UIImageView()
        var renderedWarm: Bool?
        var renderedPage: NotePage?
        var source: StickyShelfSource?
        var select: (() -> Void)?
        var setDragging: ((Bool) -> Void)?

        init() {
            super.init(frame: .zero)
            imageView.contentMode = .scaleAspectFit
            imageView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            addSubview(imageView)
            isAccessibilityElement = true
            accessibilityTraits = .button
            accessibilityHint = "Select to place this note on the page."
            let drag = UIDragInteraction(delegate: self)
            drag.isEnabled = true
            addInteraction(drag)
            addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(selectNote)))
        }
        required init?(coder: NSCoder) { fatalError("Programmatic thumbnail") }
        @objc private func selectNote() { select?() }
        override func accessibilityActivate() -> Bool { selectNote(); return true }

        func dragInteraction(_ interaction: UIDragInteraction, itemsForBeginning session: UIDragSession) -> [UIDragItem] {
            guard let source, let image = imageView.image else { return [] }
            let item = UIDragItem(itemProvider: NSItemProvider(object: source.pageID.uuidString as NSString))
            item.localObject = source
            let scale = min(bounds.width / image.size.width, bounds.height / image.size.height)
            let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
            item.previewProvider = {
                let preview = UIImageView(image: image)
                preview.frame = CGRect(origin: .zero, size: size)
                return UIDragPreview(view: preview)
            }
            return [item]
        }
        func dragInteraction(_ interaction: UIDragInteraction, sessionIsRestrictedToDraggingApplication session: UIDragSession) -> Bool { true }
        func dragInteraction(_ interaction: UIDragInteraction, sessionWillBegin session: UIDragSession) { setDragging?(true) }
        func dragInteraction(_ interaction: UIDragInteraction, session: UIDragSession, didEndWith operation: UIDropOperation) { setDragging?(false) }
    }
}

/// This view lives inside the page's own coordinate system. UIKit converts
/// screen-space drops through the scroll view's zoom and the page's fit scale.
struct StickyShelfDestination: UIViewRepresentable {
    let canvas: CGSize
    let selected: StickyShelfSource?
    let pageNumber: Int
    let place: (StickyShelfSource, CGPoint) -> Void

    func makeUIView(context: Context) -> Destination { Destination() }
    func updateUIView(_ view: Destination, context: Context) {
        view.canvas = canvas
        view.selected = selected
        view.place = place
        view.isAccessibilityElement = selected != nil
        view.accessibilityLabel = "Place sticky note on page \(pageNumber)"
        view.accessibilityIdentifier = "sticky-shelf-page-\(pageNumber)"
    }

    final class Destination: UIView, UIDropInteractionDelegate {
        var canvas: CGSize = .zero
        var selected: StickyShelfSource?
        var place: ((StickyShelfSource, CGPoint) -> Void)?

        init() {
            super.init(frame: .zero)
            addInteraction(UIDropInteraction(delegate: self))
            addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped(_:))))
            accessibilityTraits = .button
            accessibilityHint = "Places the note at the center of the visible page."
        }
        required init?(coder: NSCoder) { fatalError("Programmatic destination") }

        func place(_ source: StickyShelfSource, at point: CGPoint) {
            guard bounds.width > 0, bounds.height > 0, bounds.contains(point) else { return }
            let location = CGPoint(x: (point.x - bounds.minX) * canvas.width / bounds.width,
                                   y: (point.y - bounds.minY) * canvas.height / bounds.height)
            place?(source, location)
        }

        @objc private func tapped(_ recognizer: UITapGestureRecognizer) {
            if let selected { place(selected, at: recognizer.location(in: self)) }
        }

        override func accessibilityActivate() -> Bool {
            guard let selected, let window else { return false }
            var visible = bounds.intersection(convert(window.bounds, from: window))
            var ancestor = superview
            while let view = ancestor {
                if view.clipsToBounds { visible = visible.intersection(convert(view.bounds, from: view)) }
                ancestor = view.superview
            }
            guard !visible.isEmpty, !visible.isNull else { return false }
            place(selected, at: CGPoint(x: visible.midX, y: visible.midY))
            return true
        }

        func dropInteraction(_ interaction: UIDropInteraction, canHandle session: UIDropSession) -> Bool {
            session.localDragSession != nil && session.items.count == 1 && session.items.first?.localObject is StickyShelfSource
        }
        func dropInteraction(_ interaction: UIDropInteraction, sessionDidUpdate session: UIDropSession) -> UIDropProposal {
            UIDropProposal(operation: .copy)
        }
        func dropInteraction(_ interaction: UIDropInteraction, performDrop session: UIDropSession) {
            guard let source = session.items.first?.localObject as? StickyShelfSource else { return }
            place(source, at: session.location(in: self))
        }
    }
}

