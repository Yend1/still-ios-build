import SwiftUI

private struct ShredderWorkbench: View {
    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(hex: "#F4F0E6"), Color(hex: "#DED8C9")], startPoint: .topLeading, endPoint: .bottomTrailing)
            Image("StickyPaperGrain").resizable(resizingMode: .tile)
                .opacity(0.12).blendMode(.multiply)
        }
        .accessibilityHidden(true)
    }
}

private struct ShredderLeaf: View {
    let image: UIImage?
    let size: CGSize
    let remaining: CGFloat
    let lift: CGFloat

    var body: some View {
        ZStack(alignment: .top) {
            Color.white
            if let image { Image(uiImage: image).resizable() }
            LinearGradient(colors: [.white.opacity(0.025), .clear, Color.black.opacity(lift > 0 ? 0.075 : 0.025)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
        }
        .frame(width: size.width, height: size.height)
        .frame(height: max(0.3, size.height * remaining), alignment: .top).clipped()
        .overlay { Rectangle().strokeBorder(.black.opacity(0.12), lineWidth: 0.45) }
        .shadow(color: .black.opacity(0.11 + 0.09 * Double(lift)), radius: 0.5 + lift * 4, x: 0.4 + lift, y: 0.7 + lift * 5)
        .accessibilityHidden(true)
    }
}

/// Only the exposed sheet shortens. The rest of a marked notebook travels
/// as a fan, then waits slightly above the mouth for its turn.
private struct ShredderBundle: View {
    let stack: MarkedPaperStack
    let front: UIImage?
    let following: UIImage?
    let size: CGSize
    let remaining: CGFloat
    let lift: CGFloat
    let inSlot: Bool

    var body: some View {
        let backs = min(4, stack.pages.count - 1)
        ZStack(alignment: inSlot ? .bottom : .top) {
            ForEach(0..<backs, id: \.self) { index in
                let distance = backs - index
                let next = distance == 1 ? following : nil
                let aspect = next.map { $0.size.width / max(1, $0.size.height) } ?? (size.width / max(1, size.height))
                let width = min(size.width, size.height * aspect)
                let leafSize = CGSize(width: width, height: width / max(0.01, aspect))
                let fan = CGFloat(distance)
                ShredderLeaf(image: next, size: leafSize, remaining: CGFloat(1 - stack.pages[distance].progress), lift: 0)
                    .rotationEffect(.degrees(-Double(fan) * (inSlot ? 2.0 : 2.7)), anchor: inSlot ? .bottom : .center)
                    .offset(x: -fan * (inSlot ? 2.1 : 2.6), y: inSlot ? -size.width * 0.055 - fan * 2.3 : fan * 1.6)
            }
            ShredderLeaf(image: front, size: size, remaining: remaining, lift: lift)
        }
        .frame(width: size.width, height: size.height, alignment: inSlot ? .bottom : .top)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

@MainActor struct ShredderScreen: View {
    @ObservedObject var store: NotebookStore
    @StateObject private var run = ShredderRun()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var drawerOpen = false
    @State private var confirmingEmptyBin = false
    @State private var binMessage: String?
    @State private var held: CGPoint?
    @State private var pull: CGSize?
    @State private var returningPaper = false
    @State private var pulledClear = false
    @GestureState private var pullingPaper = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button { run.stop(); dismiss() } label: { Image(systemName: "chevron.left").frame(width: 42, height: 42) }
                    .accessibilityLabel("Close shredder").accessibilityIdentifier("shredder-close")
                Text("Shredder").font(.title2.weight(.semibold))
                Spacer()
                Button {
                    run.stop()
                    binMessage = nil
                    drawerOpen = true
                } label: { Label("Bin", systemImage: "tray").padding(.horizontal, 8).frame(minHeight: 42) }
                    .accessibilityIdentifier("shredder-bin")
            }
            .padding(.horizontal, 6)
            GeometryReader { geo in
                let layout = ShredderLayout(size: geo.size)
                ZStack(alignment: .topLeading) {
                    ShredderWorkbench()
                    machine(layout)
                    markedStack(layout)
                    if run.inserted || held != nil { looseSheet(layout) }
                    // Draw the front edge of the slot in front of the paper.
                    frontLip(layout)
                    slotAction(layout)
                }
                .coordinateSpace(name: "shredder-worktop")
                .clipped()
                .onChange(of: geo.size) { _, _ in
                    held = nil
                    if returningPaper { finishReturn() }
                    pull = nil
                }
                .onChange(of: pullingPaper) { _, active in
                    if !active && !returningPaper { pull = nil }
                }
            }
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(status).font(.subheadline.weight(.medium))
                    if run.inserted { Text("\(run.percent)% shredded").font(.caption).monospacedDigit() }
                }
                .accessibilityElement(children: .ignore).accessibilityLabel(status).accessibilityValue("\(run.percent)%")
                .accessibilityIdentifier("shredder-status")
                Spacer(minLength: 4)
                Button { toggleMotor() } label: {
                    Label(run.motorOn ? "Stop motor" : "Start motor", systemImage: run.motorOn ? "stop.fill" : "power")
                        .font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                        .padding(.horizontal, 12).frame(minHeight: 42)
                }
                .buttonStyle(.borderedProminent).tint(run.motorOn ? Color(hex: "#863D30") : Color(hex: "#365D50"))
                .accessibilityValue(run.motorOn ? "On" : "Off").accessibilityIdentifier("shredder-motor")
            }
            .padding(.horizontal, 16).padding(.vertical, 7)
        }
        .foregroundStyle(Color(hex: "#33372F"))
        .background(Color(hex: "#F5F1E8").ignoresSafeArea())
        .onAppear { run.open(store) }
        .onDisappear { run.suspend() }
        .onChange(of: phase) { _, newPhase in
            if newPhase == .active { run.open(store) }
            else {
                held = nil
                pull = nil
                returningPaper = false
                drawerOpen = false
                run.suspend()
            }
        }
        .sheet(isPresented: $drawerOpen) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Paper bin").font(.title2.weight(.semibold))
                    Spacer()
                    Button("Close") { drawerOpen = false }
                        .accessibilityLabel("Close bin").accessibilityIdentifier("shredder-bin-close")
                }
                Text(run.binCount == 1 ? "Strips from 1 page" : "Strips from \(run.binCount) pages")
                    .font(.subheadline).foregroundStyle(.secondary)
                    .accessibilityValue(String(run.binCount)).accessibilityIdentifier("shredder-bin-count")
                ShredderBinView(bin: run.bin, expanded: true)
                    .accessibilityLabel("Collected paper strips")
                if let binMessage { Text(binMessage).font(.footnote) }
                if run.binCount > 0 {
                    Button("Empty Bin", role: .destructive) { confirmingEmptyBin = true }
                        .confirmationDialog("Empty the paper bin?", isPresented: $confirmingEmptyBin, titleVisibility: .visible) {
                            Button("Empty Bin", role: .destructive) {
                                do { try run.emptyBin(); binMessage = nil }
                                catch { binMessage = error.localizedDescription }
                            }
                            Button("Cancel", role: .cancel) { }
                        } message: {
                            Text("Discard all strips in the bin? Partially shredded pages keep their remaining paper.")
                        }
                    Menu("Recover original", systemImage: "arrow.uturn.backward") {
                        ForEach(recoveryChoices) { entry in
                            let wholeBook = store.notebook(entry.bookID)?.deletedAt != nil
                            Button(wholeBook ? entry.title : "\(entry.title) · Page \(entry.pageNumber)") {
                                do {
                                    let restored = try store.restoreShreddedPage(bookID: entry.bookID, pageID: entry.pageID)
                                    run.suspend()
                                    run.open(store)
                                    binMessage = wholeBook ? "Notebook recovered." :
                                        (restored == entry.pageID ? "Page recovered." : "Original recovered beside the remaining paper.")
                                } catch {
                                    binMessage = error.localizedDescription
                                }
                            }
                        }
                    }
                }
            }
            .padding(20).presentationDetents([.medium, .large])
        }
        .alert("Shredder", isPresented: Binding(get: { run.error != nil }, set: { if !$0 { run.error = nil } })) {
            Button("OK") { run.error = nil }
        } message: { Text(run.error ?? "") }
    }

    private var status: String {
        if run.feeding { return "Feeding" }
        if run.inserted { return run.progress > 0 ? "Paused" : "Paper in slot" }
        return run.motorOn ? "Motor running" : "Motor off"
    }

    private var recoveryChoices: [ShredBinEntry] {
        var books = Set<UUID>()
        return store.shredBinEntries.filter { entry in
            store.notebook(entry.bookID)?.deletedAt == nil || books.insert(entry.bookID).inserted
        }
    }

    private func machine(_ layout: ShredderLayout) -> some View {
        let box = layout.machine
        return ZStack {
            Image("ShredderClear").resizable().interpolation(.high)
            CutterShafts(width: box.width, height: box.height, spinning: run.motorOn)
            ShredderBinView(bin: run.bin)
                .allowsHitTesting(false).accessibilityHidden(true)
            if run.motorOn {
                Circle().fill(Color(hex: "#BCDCCB")).frame(width: max(2, box.width * 0.009))
                    .shadow(color: Color.green.opacity(0.55), radius: 2)
                    .position(x: box.width * 0.825, y: box.height * 0.123)
            }
            Button { toggleMotor() } label: {
                Color.clear.frame(width: max(44, box.width * 0.12), height: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(run.motorOn ? "Stop shredder switch" : "Start shredder switch")
            .position(x: box.width * 0.828, y: box.height * 0.135)
        }
        .frame(width: box.width, height: box.height)
        .position(x: box.midX, y: box.midY)
    }

    private func frontLip(_ layout: ShredderLayout) -> some View {
        let box = layout.machine
        return Image("ShredderClear").resizable()
            .frame(width: box.width, height: box.height)
            .mask(alignment: .topLeading) {
                Rectangle().frame(width: layout.slotWidth, height: max(1.3, box.height * 0.009))
                    .offset(x: layout.slot.x - box.minX - layout.slotWidth / 2, y: layout.slot.y - box.minY + 1)
            }
            .position(x: box.midX, y: box.midY).allowsHitTesting(false).accessibilityHidden(true)
    }

    private func slotAction(_ layout: ShredderLayout) -> some View {
        Button { held = nil; run.placeInSlot() } label: {
            Color.clear.frame(width: layout.slotWidth, height: 14).contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(run.active == nil || run.inserted)
        .accessibilityLabel("Feed marked paper into slot").accessibilityIdentifier("shredder-slot")
        .position(x: layout.slot.x, y: layout.slot.y + 3)
    }

    @ViewBuilder private func markedStack(_ layout: ShredderLayout) -> some View {
        if let stack = run.active {
            let size = layout.paperSize(run.image, docked: false)
            let remaining = CGFloat(1 - stack.first.progress)
            let topVisible = held == nil && !run.inserted
            let groups = run.stacks
            let selectedIndex = groups.firstIndex { $0.id == stack.id } ?? 0
            let otherCount = min(3, max(0, groups.count - 1))
            let tableTop = topVisible ? stack : (otherCount > 0 ? groups[(selectedIndex + 1) % groups.count] : nil)
            ZStack {
                ForEach(0..<otherCount, id: \.self) { layer in
                    let distance = otherCount - layer
                    let other = groups[(selectedIndex + distance) % groups.count]
                    let next = distance == 1 ? run.nextStackImage : nil
                    let offset = CGFloat(distance - (topVisible ? 0 : 1))
                    ShredderBundle(stack: other, front: next, following: nil,
                                   size: layout.paperSize(next, docked: false),
                                   remaining: CGFloat(1 - other.first.progress), lift: 0, inSlot: false)
                        .rotationEffect(.degrees(-3 - Double(offset) * 2.6))
                        .offset(x: -offset * 5.0, y: offset * 3.2)
                }
                if topVisible {
                    ShredderBundle(stack: stack, front: run.image, following: run.nextImage,
                                   size: size, remaining: remaining, lift: 0.12, inSlot: false)
                        .rotationEffect(.degrees(-3))
                }
                if !run.inserted {
                    Rectangle().fill(Color.clear).frame(width: max(44, size.width), height: max(44, size.height))
                        .contentShape(Rectangle())
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Marked paper stack, " + stack.first.title)
                        .accessibilityValue("\(stack.pages.count) marked, \(Int((remaining * 100).rounded()))% of top page remaining")
                        .accessibilityAddTraits(.isButton).accessibilityIdentifier("shredder-stack")
                        .accessibilityAction { run.placeInSlot() }
                        .gesture(pickup(layout, size: size))
                }
            }
            .position(x: layout.stack.x, y: layout.stack.y)
            if let tableTop {
                let tableSize = topVisible ? size : layout.paperSize(run.nextStackImage, docked: false)
                HStack(spacing: 3) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(tableTop.first.title).font(.caption.weight(.semibold)).lineLimit(1)
                        Text(tableTop.first.markedAsNotebook ? (tableTop.pages.count == 1 ? "Notebook · 1 page" : "Notebook · \(tableTop.pages.count) pages") : "Page \(tableTop.first.pageNumber)")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                    if run.stacks.count > 1 && topVisible {
                        Button { run.nextStack() } label: { Image(systemName: "chevron.right").frame(width: 36, height: 40) }
                            .accessibilityLabel("Next marked item")
                    }
                }
                .frame(width: max(92, layout.stackWidth * 1.50))
                .position(x: max(layout.stack.x, 54), y: layout.stack.y + tableSize.height / 2 + 18)
            }
        } else {
            VStack(spacing: 6) {
                Text("No marked paper").font(.headline)
                Text("Mark a page or notebook for shredding to add it here.").font(.caption).foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.center).frame(width: layout.stackWidth * 1.7)
            .position(x: max(layout.stack.x, layout.stackWidth * 0.89), y: layout.stack.y)
        }
    }

    private func pickup(_ layout: ShredderLayout, size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 3, coordinateSpace: .named("shredder-worktop"))
            .onChanged { drag in
                guard !run.inserted else { return }
                let center = CGPoint(x: layout.stack.x + drag.translation.width, y: layout.stack.y + drag.translation.height)
                held = center
                let loose = layout.paperSize(run.image, docked: true)
                let tip = CGPoint(x: center.x, y: center.y + loose.height * (CGFloat(1 - run.progress) - 0.5))
                if layout.reachesSlot(tip) && drag.translation.height > 5 {
                    held = nil
                    run.placeInSlot()
                }
            }
            .onEnded { drag in
                guard !run.inserted else { held = nil; return }
                if layout.reachesSlot(drag.location) { run.placeInSlot() }
                withAnimation(reduceMotion ? nil : .spring(duration: 0.24)) { held = nil }
            }
    }

    private func toggleMotor() {
        guard pull == nil, !returningPaper else { return }
        run.toggleMotor()
    }

    private func finishReturn() {
        guard returningPaper else { return }
        run.pullOut()
        returningPaper = false
        pull = nil
    }

    private func withdrawPaper(_ layout: ShredderLayout) -> some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .named("shredder-worktop"))
            .updating($pullingPaper) { _, active, _ in active = true }
            .onChanged { drag in
                guard run.inserted, !run.motorOn, run.progress < 1, !returningPaper else { return }
                if pull == nil { pulledClear = false }
                if !layout.linesUpWithSlot(drag.translation) { pulledClear = true }
                pull = drag.translation
            }
            .onEnded { drag in
                guard run.inserted, !run.motorOn, run.progress < 1, !returningPaper else { return }
                if pulledClear && layout.linesUpWithSlot(drag.translation) {
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.12)) { pull = nil }
                    return
                }
                pull = drag.translation
                if reduceMotion {
                    run.pullOut()
                    pull = nil
                } else {
                    withAnimation(.easeOut(duration: 0.22), completionCriteria: .logicallyComplete) {
                        returningPaper = true
                    } completion: {
                        finishReturn()
                    }
                }
            }
    }

    @ViewBuilder private func looseSheet(_ layout: ShredderLayout) -> some View {
        let size = layout.paperSize(run.image, docked: true)
        let remaining = CGFloat(1 - run.progress)
        let visible = size.height * remaining
        let parkedSize = layout.paperSize(run.image, docked: false)
        let offset = pull ?? .zero
        let dockCenter = CGPoint(x: layout.slot.x + offset.width,
                                 y: layout.slot.y - size.height / 2 + 1 + offset.height)
        // Match the top of the shortened sheet to its position on the stack.
        let stackCenter = CGPoint(x: layout.stack.x, y: layout.stack.y - parkedSize.height * (1 - remaining))
        let center = returningPaper ? stackCenter : (held ?? dockCenter)
        let lifted = held != nil || pull != nil
        ZStack(alignment: .bottom) {
            if let stack = run.active {
                ShredderBundle(stack: stack, front: run.image, following: run.nextImage, size: size,
                               remaining: remaining, lift: returningPaper ? 0.12 : (lifted ? 0.92 : 0.10),
                               inSlot: run.inserted)
                .rotationEffect(.degrees(returningPaper ? -3 : (held == nil || reduceMotion ? 0 : -2.2)))
            }
            if run.inserted {
                Rectangle().fill(Color.clear).frame(width: max(size.width, 44), height: max(visible, 32))
                    .contentShape(Rectangle()).accessibilityElement(children: .ignore)
                    .accessibilityLabel("Paper in shredder")
                    .accessibilityValue("\(100 - run.percent)% remaining")
                    .accessibilityHint("When the motor is off, drag the paper free. Release over the slot to put it back, or elsewhere to return it to the stack.")
                    .accessibilityIdentifier("shredder-paper").accessibilityAddTraits(.isButton)
                    .accessibilityAction { if !returningPaper { run.pullOut() } }
                    .gesture(withdrawPaper(layout), including: run.motorOn || returningPaper ? .none : .all)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .bottom)
        .scaleEffect(returningPaper ? parkedSize.width / max(1, size.width) : 1)
        .position(center)
        .zIndex(returningPaper || (pull != nil && !(pulledClear && layout.linesUpWithSlot(offset))) ? 1 : 0)
    }
}
