import SwiftUI
import UIKit

struct MarkedPaperStack: Identifiable {
    let id: UUID
    let pages: [ShredQueueItem]
    var first: ShredQueueItem { pages[0] }
}

private struct ShredPaperPicture: Equatable {
    let original: NotePage
    let live: NotePage?
    let remaining: Double
    let assets: URL
    let warm: Bool
    let longestEdge: CGFloat

    func render() -> UIImage {
        let canvas = original.canvas.size
        let scale = min(2, longestEdge / max(1, canvas.width, canvas.height))
        let size = CGSize(width: canvas.width * scale, height: canvas.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            let cg = context.cgContext
            cg.scaleBy(x: scale, y: scale)
            PageRenderer.draw(page: original, assets: assets, in: cg, warm: warm)
            if let live {
                cg.scaleBy(x: canvas.width / live.canvas.size.width,
                           y: canvas.height * remaining / live.canvas.size.height)
                PageRenderer.draw(page: live, assets: assets, in: cg, warm: warm)
            }
        }
    }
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
    private var checkpoint: Task<Void, Never>?
    private var previewJob: Task<Void, Never>?
    private var previews: [UUID: (ShredPaperPicture, UIImage)] = [:]
    private let worker = ShredderCutWorker()
    private var saved = 0.0
    private var wroteDuringFeed = false
    private let feedback = ShredderFeedback()
    var active: MarkedPaperStack? { stacks.first { $0.id == selection } }
    var feeding: Bool { inserted && motorOn }
    var percent: Int { Int((progress * 100).rounded(.down)) }

    func open(_ store: NotebookStore) {
        self.store = store
        let entries = store.shredBinEntries
        let references = Dictionary(entries.map { ($0.seed, $0) }, uniquingKeysWith: { _, last in last })
        bin.restore(entries.map { .init(seed: $0.seed, progress: CGFloat($0.consumedFraction), clearedThrough: CGFloat($0.clearedThrough)) }) { seed in
            guard let entry = references[seed],
                  let page = store.shredOriginal(bookID: entry.bookID, pageID: entry.pageID) else { return nil }
            return ShredPaperPicture(original: page, live: nil, remaining: 1, assets: store.assets,
                                     warm: store.library.preferences.warmPaper, longestEdge: 120).render()
        }
        binCount = entries.count
        refreshQueue()
    }

    func emptyBin() throws {
        guard let store else { return }
        try store.emptyShredderBin()
        bin.reset()
        binCount = store.shredBinEntries.count
        if inserted, let item = active?.first, let image {
            bin.beginPage(image, seed: item.seed, startingAt: CGFloat(progress))
        }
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
        previewJob?.cancel()
        image = picture(item, longestEdge: 880).map { job in
            if let (existing, image) = previews[job.original.id], existing == job { return image }
            return job.render()
        }
        let nextGroup = stacks.count > 1 ? stacks.firstIndex { $0.id == stack?.id }.map { stacks[($0 + 1) % stacks.count] } : nil
        let following = picture(stack?.pages.dropFirst().first, longestEdge: 880)
        let separate = picture(nextGroup?.first, longestEdge: 235)
        let jobs = [following, separate].compactMap { $0 }
        previews = previews.filter { entry in jobs.contains(entry.value.0) }
        nextStackImage = separate.flatMap { previews[$0.original.id]?.1 }
        nextImage = following.flatMap { previews[$0.original.id]?.1 } ?? (following == nil ? nextStackImage : nil)
        let missing = jobs.filter { previews[$0.original.id] == nil }
        guard !missing.isEmpty else { return }
        previewJob = Task { [weak self] in
            for job in missing {
                guard !Task.isCancelled else { return }
                let image = await Task.detached(priority: .utility) { autoreleasepool { job.render() } }.value
                guard !Task.isCancelled, let self else { return }
                self.previews[job.original.id] = (job, image)
                if job == separate { self.nextStackImage = image }
                if job == following || following == nil { self.nextImage = image }
            }
        }
    }

    private func picture(_ item: ShredQueueItem?, longestEdge: CGFloat) -> ShredPaperPicture? {
        guard let item, let store, let original = store.shredOriginal(bookID: item.bookID, pageID: item.pageID) else { return nil }
        let live = item.progress > 0 ? store.notebook(item.bookID)?.pages.first(where: { $0.id == item.pageID }) : nil
        return ShredPaperPicture(original: original, live: live, remaining: 1 - item.progress, assets: store.assets,
                                 warm: store.library.preferences.warmPaper, longestEdge: longestEdge)
    }

    func nextStack() {
        guard !inserted, checkpoint == nil, stacks.count > 1,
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
        if motorOn {
            stopMotor()
            if let item = active?.first { enqueueCheckpoint(item, to: progress) }
        } else {
            motorOn = true
            if inserted { startFeeding() }
            else { playIdleMotor() }
        }
    }

    func pullOut() {
        guard inserted, !motorOn, progress < 1,
              let index = stacks.firstIndex(where: { $0.id == selection }) else { return }
        // The same page goes back on top. Its loaded preview already covers the visible remnant.
        let stack = stacks[index]
        var pages = stack.pages
        pages[0].progress = progress
        stacks[index] = MarkedPaperStack(id: stack.id, pages: pages)
        inserted = false
    }

    private func stopMotor() {
        timer?.cancel()
        timer = nil
        motorOn = false
        feedback.stop()
    }

    // Leaving the shredder flushes the exact visible cut, even if the paper is back on the stack.
    func stop() {
        stopMotor()
        checkpoint?.cancel()
        checkpoint = nil
        if let item = active?.first, progress > saved {
            guard persist() else { return }
            if progress == 1 { finishSheet(item) }
        }
        if wroteDuringFeed, let store {
            wroteDuringFeed = false
            if store.saveStatus != "Saved on this device" && !store.saveNow() {
                fail(ShredError.invalidFraction, in: store)
            }
        }
    }

    func suspend() {
        stop()
        previewJob?.cancel()
        previewJob = nil
        previews.removeAll()
        inserted = false
        image = nil
        nextImage = nil
        nextStackImage = nil
        stacks = []
        bin.reset()
    }

    private func playIdleMotor() {
        feedback.play(.idle, enabled: motorOn && store?.library.preferences.haptics == true)
    }

    private func startFeeding() {
        guard timer == nil, let store else { return }
        feedback.play(.shredding, enabled: store.library.preferences.haptics)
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
        if let store, store.saveStatus == "Save failed" { fail(ShredError.invalidFraction, in: store); return }
        guard let item = active?.first else { stop(); return }
        let value = min(1, progress + seconds / 6.2)
        // Rendering stays smooth while library checkpoints are batched. Stop and exit save the exact last cut.
        if value > progress {
            progress = value
            bin.feed(CGFloat(value))
        }
        guard value == 1 || value - saved >= 0.16, let store else { return }
        // Give a slow disk time to finish the last partial checkpoint. The
        // animation and final cut can continue without queuing redundant snapshots.
        if value < 1 && wroteDuringFeed && store.saveStatus == "Saving…" { return }
        enqueueCheckpoint(item, to: value)
    }

    private func enqueueCheckpoint(_ item: ShredQueueItem, to value: Double) {
        guard checkpoint == nil, value > saved, let store else { return }
        do {
            guard let cut = try store.nextShredderCut(bookID: item.bookID, pageID: item.pageID, to: value) else { return }
            checkpoint = Task { [weak self, worker] in
                do {
                    let prepared = try await worker.prepare(cut)
                    guard !Task.isCancelled, let self else { prepared.discard(); return }
                    try store.commitShredderCut(prepared, synchronously: false)
                    self.checkpoint = nil
                    self.wroteDuringFeed = true
                    if self.saved <= (cut.prior?.clearedThrough ?? 0) { self.binCount += 1 }
                    self.saved = value
                    if value == 1 { self.finishSheet(item) }
                    else if !self.motorOn { self.enqueueCheckpoint(item, to: self.progress) }
                } catch {
                    guard !Task.isCancelled, let self else { return }
                    self.fail(error, in: store)
                }
            }
        } catch { fail(error, in: store) }
    }

    private func finishSheet(_ item: ShredQueueItem) {
        let next = active?.pages.dropFirst().first?.pageID
        inserted = false
        refreshQueue(prefer: next)
        if motorOn, item.markedAsNotebook, let next, let nextItem = active?.first,
           nextItem.pageID == next, nextItem.bookID == item.bookID, let image {
            inserted = true
            bin.beginPage(image, seed: nextItem.seed, startingAt: CGFloat(progress))
        } else {
            timer?.cancel()
            timer = nil
            playIdleMotor()
        }
    }

    @discardableResult private func persist() -> Bool {
        guard let store, let item = active?.first else { return false }
        do {
            if progress <= saved { return true }
            try store.advanceShredding(bookID: item.bookID, pageID: item.pageID, to: progress)
            wroteDuringFeed = false
            binCount = store.shredBinEntries.count
            saved = progress
            return true
        } catch {
            fail(error, in: store)
            return false
        }
    }

    private func fail(_ reason: Error, in store: NotebookStore) {
        timer?.cancel(); timer = nil
        checkpoint?.cancel(); checkpoint = nil
        inserted = false; motorOn = false
        feedback.stop()
        error = reason.localizedDescription
        open(store)
    }
}
