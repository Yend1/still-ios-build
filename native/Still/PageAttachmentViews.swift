import SwiftUI
import QuickLook

struct PageVoicePicker: View {
    let choose: (DeckFile) -> Void
    @State private var clips: [DeckFile] = []
    @State private var loaded = false
    @State private var failure: String?
    var body: some View {
        List {
            ForEach(clips) { clip in
                Button { choose(clip) } label: {
                    Label {
                        VStack(alignment: .leading) {
                            Text(clip.name)
                            Text(clip.date, format: .dateTime.month().day().hour().minute()).font(.caption).foregroundStyle(.secondary)
                        }
                    } icon: { Image(systemName: "waveform") }
                }
            }
            if let failure { Text(failure) }
            else if loaded && clips.isEmpty { Text("Record a voice note in Still to place it here.") }
        }
        .onReceive(NotificationCenter.default.publisher(for: VoiceNoteNaming.changed)) { _ in Task { await refresh() } }
        .task { await refresh() }
    }
    private func refresh() async {
        do { clips = try await Task.detached { try DeckFiles.list().filter(\.audio) }.value }
        catch { failure = error.localizedDescription }
        loaded = true
    }
}

private struct AttachmentPreview: UIViewControllerRepresentable {
    let url: URL
    final class Source: NSObject, QLPreviewControllerDataSource {
        let url: URL
        init(_ url: URL) { self.url = url }
        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem { url as NSURL }
    }
    func makeCoordinator() -> Source { Source(url) }
    func makeUIViewController(context: Context) -> QLPreviewController {
        let controller = QLPreviewController()
        controller.dataSource = context.coordinator
        return controller
    }
    func updateUIViewController(_ controller: QLPreviewController, context: Context) {}
}

struct PageAttachmentsSurface: View {
    let items: [PageAttachment]
    let canvas: CGSize
    let assets: URL
    let editable: Bool
    let move: (UUID, CGPoint) -> Void
    let remove: (UUID) -> Void
    let report: (String) -> Void
    @StateObject private var player = VoiceDeck()
    @State private var playingID: UUID?
    @State private var playingFile: OpenPageAttachment?
    @State private var preview: OpenPageAttachment?
    @State private var draggingID: UUID?
    @State private var movingCenter: CGPoint?
    @Environment(\.scenePhase) private var phase

    var body: some View {
        ZStack {
            ForEach(items) { item in
                let rect = item.frame(on: canvas, at: draggingID == item.id ? movingCenter : nil)
                let active = item.id == playingID
                ZStack {
                    Canvas { graphics, size in
                        graphics.withCGContext { item.draw(in: $0, rect: CGRect(origin: .zero, size: size),
                            playing: active && player.mode == .playing,
                            progress: active && player.duration > 0 ? player.elapsed / player.duration : 0) }
                    }.allowsHitTesting(false)
                    AttachmentControl(name: item.name, value: item.audio ? (active ? player.mode.rawValue : "ready") : "File", editable: editable, activate: {
                        do {
                            if item.audio {
                                if playingID != item.id {
                                    let opened = try OpenPageAttachment(item, assets: assets)
                                    player.select(DeckFile(url: opened.file, date: Date()))
                                    playingFile = opened
                                    playingID = item.id
                                }
                                player.play()
                            } else { preview = try OpenPageAttachment(item, assets: assets) }
                        } catch { report(error.localizedDescription) }
                    }, drag: { delta, state in
                        let p = CGPoint(x: item.center.x + delta.x/canvas.width, y: item.center.y + delta.y/canvas.height)
                        if state == .ended { move(item.id, item.clamped(p, canvas: canvas)) }
                        if state == .began || state == .changed { draggingID = item.id; movingCenter = p }
                        else { draggingID = nil; movingCenter = nil }
                    }, inspect: {
                        do { preview = try OpenPageAttachment(item, assets: assets) } catch { report(error.localizedDescription) }
                    }, remove: {
                        if playingID == item.id { player.stop(); playingID = nil; playingFile = nil }
                        remove(item.id)
                    })
                }
                .frame(width: rect.width, height: rect.height)
                .position(x: rect.midX, y: rect.midY)
            }
        }
        .frame(width: canvas.width, height: canvas.height)
        .onDisappear { player.stop() }
        .onChange(of: phase) { _, phase in if phase != .active { player.stop() } }
        .onChange(of: player.error) { _, error in if let error { report(error); player.error = nil } }
        .sheet(item: $preview) { opened in
            NavigationStack {
                Group {
                    if QLPreviewController.canPreview(opened.file as NSURL) { AttachmentPreview(url: opened.file) }
                    else { Label(opened.file.lastPathComponent, systemImage: "doc") }
                }
                .navigationTitle(opened.file.lastPathComponent).navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Done") { preview = nil } }
                    ToolbarItem(placement: .primaryAction) { ShareLink(item: opened.file) }
                }
            }
        }
    }
}

protocol AttachmentTouchTarget: AnyObject {}

private struct AttachmentControl: UIViewRepresentable {
    let name: String
    let value: String
    let editable: Bool
    let activate: () -> Void
    let drag: (CGPoint, UIGestureRecognizer.State) -> Void
    let inspect: () -> Void
    let remove: () -> Void
    func makeUIView(context: Context) -> Control { Control() }
    func updateUIView(_ view: Control, context: Context) {
        view.model = self
        view.pan.isEnabled = editable
        view.accessibilityLabel = name
        view.accessibilityValue = value
        view.accessibilityIdentifier = "notebook-page-attachment"
    }
    final class Control: UIView, AttachmentTouchTarget, UIGestureRecognizerDelegate, UIContextMenuInteractionDelegate {
        var model: AttachmentControl?
        lazy var pan = UIPanGestureRecognizer(target: self, action: #selector(dragged(_:)))
        override init(frame: CGRect) {
            super.init(frame: frame)
            let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
            for g in [tap as UIGestureRecognizer, pan] {
                g.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
                g.delegate = self
                addGestureRecognizer(g)
            }
            tap.require(toFail: pan)
            addInteraction(UIContextMenuInteraction(delegate: self))
            isAccessibilityElement = true
            accessibilityTraits = .button
        }
        required init?(coder: NSCoder) { fatalError() }
        override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
            if event?.allTouches?.contains(where: { $0.type == .pencil }) == true { return false }
            return super.point(inside: point, with: event)
        }
        @objc private func tapped() { model?.activate() }
        override func accessibilityActivate() -> Bool { tapped(); return true }
        @objc private func dragged(_ g: UIPanGestureRecognizer) { model?.drag(g.translation(in: self), g.state) }
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            gestureRecognizer === pan && other is UIPanGestureRecognizer && other.view.map { isDescendant(of: $0) } == true
        }
        func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
            guard let model else { return nil }
            return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
                var actions = [UIAction(title: "Open file", image: UIImage(systemName: "doc")) { _ in model.inspect() }]
                if model.editable { actions.append(UIAction(title: "Remove from page", image: UIImage(systemName: "minus.circle"), attributes: .destructive) { _ in model.remove() }) }
                return UIMenu(children: actions)
            }
        }
    }
}
