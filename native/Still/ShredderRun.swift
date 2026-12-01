import SwiftUI
import UIKit

struct MarkedPaperStack: Identifiable {
    let id: UUID
    let pages: [ShredQueueItem]
    var first: ShredQueueItem { pages[0] }
}

@MainActor final class ShredderRun: ObservableObject {
    @Published private(set) var stacks: [MarkedPaperStack] = []
    @Published private(set) var selection: UUID?
    @Published private(set) var motorOn = false
    @Published private(set) var inserted = false
    @Published private(set) var progress = 0.0
    @Published private(set) var image: UIImage?
    @Published private(set) var nextImage: UIImage?
    @Published private(set) var nextStackImage: UIImage?
    @Published private(set) var binCount = 0
    @Published var error: String?
    let bin = ShredderBin()
    private weak var store: NotebookStore?
    private var timer: Task<Void, Never>?
    private var saved = 0.0
    private let feedback = ShredderFeedback()
    var active: MarkedPaperStack? { stacks.first { $0.id == selection } }
    var feeding: Bool { inserted && motorOn }
    var percent: Int { Int((progress * 100).rounded(.down)) }

    func open(_ store: NotebookStore) {
        self.store = store
        let entries = store.shredBinEntries
        let references = Dictionary(entries.map { ($0.seed, $0) }, uniquingKeysWith: { _, last in last })
        bin.restore(entries.map { .init(seed: $0.seed, progress: CGFloat($0.consumedFraction), thumbnail: nil) }) { seed in
            guard let entry = references[seed],
                  let page = store.shredOriginal(bookID: entry.bookID, pageID: entry.pageID) else { return nil }
            return Self.render(page, store: store, longestEdge: 120)
        }
        binCount = entries.count
        refreshQueue()
    }

    private static func render(_ page: NotePage, store: NotebookStore, longestEdge: CGFloat) -> UIImage {
        let size = page.canvas.size
        return PageRenderer.image(page: page, assets: store.assets, warm: store.library.preferences.warmPaper,
                                  scale: min(2, longestEdge / max(1, size.width, size.height)))
    }

    private func refreshQueue(prefer pageID: UUID? = nil) {
        guard let store else { return }
        var order: [UUID] = []
        var grouped: [UUID: [ShredQueueItem]] = [:]
        for page in store.shredQueue {
            let group = page.markedAsNotebook ? page.bookID : page.pageID
            if grouped[group] == nil { order.append(group) }
            grouped[group, default: []].append(page)
        }
        stacks = order.compactMap { id in grouped[id].map { MarkedPaperStack(id: id, pages: $0) } }
        let next = pageID.flatMap { page in stacks.first { $0.first.pageID == page } }
            ?? stacks.first { $0.id == selection } ?? stacks.first
        load(next)
    }

    private func load(_ stack: MarkedPaperStack?) {
        selection = stack?.id
        let item = stack?.first
        progress = item?.progress ?? 0
        saved = progress
        image = paperImage(item, longestEdge: 880)
        let nextGroup = stacks.count > 1 ? stacks.firstIndex { $0.id == stack?.id }.map { stacks[($0 + 1) % stacks.count] } : nil
        nextStackImage = paperImage(nextGroup?.first, longestEdge: 235)
        if let nextSheet = stack?.pages.dropFirst().first {
            nextImage = paperImage(nextSheet, longestEdge: 235)
        } else {
            nextImage = nextStackImage
        }
    }

    private func paperImage(_ item: ShredQueueItem?, longestEdge: CGFloat) -> UIImage? {
        guard let item, let store, let original = store.shredOriginal(bookID: item.bookID, pageID: item.pageID) else { return nil }
        let base = Self.render(original, store: store, longestEdge: longestEdge)
        guard item.progress > 0, let live = store.notebook(item.bookID)?.pages.first(where: { $0.id == item.pageID }) else { return base }
        // The surviving paper may have been written on since it was pulled from the rollers.
        let top = Self.render(live, store: store, longestEdge: longestEdge)
        let format = UIGraphicsImageRendererFormat()
        format.scale = base.scale
        return UIGraphicsImageRenderer(size: base.size, format: format).image { _ in
            base.draw(at: .zero)
            top.draw(in: CGRect(x: 0, y: 0, width: base.size.width, height: base.size.height * CGFloat(1 - item.progress)))
        }
    }

    func nextStack() {
        guard !inserted, stacks.count > 1,
              let current = stacks.firstIndex(where: { $0.id == selection }) else { return }
        load(stacks[(current + 1) % stacks.count])
    }

    func placeInSlot() {
        guard !inserted, let item = active?.first, let image else { return }
        inserted = true
        bin.beginPage(image, seed: item.seed, startingAt: CGFloat(progress))
        if motorOn { startFeeding() }
    }

    func toggleMotor() {
        if motorOn { stop() }
        else {
            motorOn = true
            if inserted { startFeeding() }
        }
    }

    func pullOut() {
        guard inserted, !motorOn else { return }
        let page = active?.first.pageID
        guard persist() else { return }
        inserted = false
        refreshQueue(prefer: page)
    }

    func stop() {
        timer?.cancel()
        timer = nil
        motorOn = false
        feedback.stop()
        if inserted { _ = persist() }
    }

    func suspend() {
        stop()
        inserted = false
        image = nil
        nextImage = nil
        nextStackImage = nil
        stacks = []
        bin.reset()
    }

    private func startFeeding() {
        guard timer == nil, let store else { return }
        feedback.grip(enabled: store.library.preferences.haptics)
        timer = Task { @MainActor [weak self] in
            var previous = ProcessInfo.processInfo.systemUptime
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 33_000_000) } catch { break }
                guard let self, self.feeding else { break }
                let now = ProcessInfo.processInfo.systemUptime
                self.advance(seconds: min(0.09, max(0, now - previous)))
                previous = now
                self.feedback.tick(now)
            }
        }
    }

    func advance(seconds: Double) {
        guard feeding, seconds.isFinite, seconds > 0 else { return }
        guard let item = active?.first else { stop(); return }
        let value = min(1, progress + seconds / 6.2)
        // Rendering stays smooth while library checkpoints are batched. Stop and exit save the exact last cut.
        progress = value
        bin.feed(CGFloat(value))
        if value >= 1 {
            guard persist() else { return }
            let bundle = item.markedAsNotebook ? item.bookID : nil
            let next = active?.pages.dropFirst().first?.pageID
            inserted = false
            refreshQueue(prefer: next)
            if let bundle, active?.first.bookID == bundle, active?.first.markedAsNotebook == true,
               let nextItem = active?.first, let image {
                inserted = true
                bin.beginPage(image, seed: nextItem.seed, startingAt: CGFloat(progress))
            } else {
                timer?.cancel()
                timer = nil
                feedback.stop()
            }
        } else if value - saved >= 0.16 {
            _ = persist()
        }
    }

    @discardableResult private func persist() -> Bool {
        guard let store, let item = active?.first else { return false }
        guard progress > saved else { return true }
        do {
            try store.advanceShredding(bookID: item.bookID, pageID: item.pageID, to: progress)
            if saved == 0 { binCount = store.shredBinEntries.count }
            saved = progress
            return true
        } catch {
            timer?.cancel()
            timer = nil
            motorOn = false
            inserted = false
            feedback.stop()
            self.error = error.localizedDescription
            open(store)
            return false
        }
    }
}
