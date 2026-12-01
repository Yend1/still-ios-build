#if DEBUG && targetEnvironment(simulator)
import PencilKit
import SwiftUI

enum FocusedNotebookFixture {
    static let closedCover = ProcessInfo.processInfo.arguments.contains("--focused-closed-sticky-tests")
    static let shredderLibrary = ProcessInfo.processInfo.arguments.contains("--focused-shredder-tests")
    static let runID: UUID? = {
        let process = ProcessInfo.processInfo
        guard closedCover || shredderLibrary || process.arguments.contains("--focused-notebook-tests"),
              let value = process.environment["STILL_FOCUSED_RUN"] else { return nil }
        return UUID(uuidString: value)
    }()

    @MainActor static func store(for runID: UUID) -> NotebookStore {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("StillFocusedTests", isDirectory: true)
            .appendingPathComponent(runID.uuidString, isDirectory: true)
        let store = NotebookStore(root: directory, seed: false)
        if closedCover {
            if store.notebook(runID) == nil { seedStickyNotes(store, activeID: runID) }
            return store
        }
        if store.notebook(runID) == nil {
            var firstPage = NotePage.devicePaper(.ruled)
            if shredderLibrary { firstPage.text = "Weekend list\nPick up envelopes\nReturn library books" }
            let source = Notebook(id: runID, title: "Index", pages: [firstPage, .devicePaper(.ruled)])
            var projectPage = NotePage.devicePaper(.ruled)
            if shredderLibrary { projectPage.text = "Garden plan\nMeasure the beds\nOrder seeds" }
            let target = Notebook(title: "Project notes", lastPage: 1,
                                  pages: [projectPage, .devicePaper(.ruled), .devicePaper(.ruled)])
            store.library = Library(notebooks: [source, target], folders: [], folderNodes: [])
            store.saveNow()
        }
        return store
    }

    @MainActor private static func seedStickyNotes(_ store: NotebookStore, activeID: UUID) {
        typealias Mark = [(Int, Int)]
        // Draw into ordinary PencilKit layers so the editor and its thumbnails render the same ink.
        func note(_ title: String, _ color: String, _ marks: [Mark], id: UUID = UUID()) -> Notebook {
            let strokes = marks.compactMap { points -> PKStroke? in
                var stroke = BallpointStroke(width: 5.5, color: UIColor(white: 0.16, alpha: 1), startTime: 0)
                for (index, point) in points.enumerated() {
                    let location = CGPoint(x: CGFloat(86 + 3 * point.0), y: CGFloat(114 + 3 * point.1))
                    stroke.append(at: location, time: Double(index) / 60, pressure: 0.55, azimuth: 0, altitude: .pi / 2)
                }
                return stroke.stroke()
            }
            var page = NotePage.devicePaper(.blank)
            page.stickyColor = color
            page.layers[0].setDrawing(PKDrawing(strokes: strokes))
            return Notebook(id: id, title: title, color: color, folder: "Quick Notes", pages: [page], kind: .quickNote)
        }
        let groceries = note("Groceries", "#FFF29A", [
            [(1,11),(15,10),(16,24),(2,25),(1,11)],
            [(29,28),(32,5),(37,20),(47,4),(45,27)],
            [(52,15),(50,25),(54,27)], [(53,9),(53,8)],
            [(57,25),(62,3),(64,2),(63,11),(58,22),(60,26),(66,24)],
            [(68,26),(73,3)], [(80,13),(70,20),(80,26)],
            [(1,47),(16,48),(15,60),(1,61),(1,47)],
            [(28,43),(51,41)], [(40,42),(37,61)],
            [(43,55),(51,52),(52,48),(48,47),(44,51),(43,57),(46,61),(53,59)],
            [(66,48),(61,47),(56,52),(55,57),(58,60),(64,53),(67,47),(65,58),(69,60)]
        ], id: activeID)
        let sketch = note("Paper plane", "#A8DFF2", [
            [(1,31),(27,24),(60,13),(88,4),(70,30),(51,56),(38,40),(29,49),(25,37),(1,31)],
            [(26,37),(56,20),(85,6),(38,40)], [(38,41),(30,48)],
            [(4,56),(9,54),(14,51)], [(19,48),(22,44)]
        ])
        let meeting = note("Call at three", "#FFAEBD", [
            [(6,14),(10,9),(17,8),(20,11),(19,17),(13,22),(20,21),(23,25),(21,33),(15,37),(8,37),(4,34)],
            [(31,49),(35,18),(34,28),(40,18),(45,18),(47,22),(46,28),(41,32),(35,32)],
            [(52,34),(55,19),(53,30),(61,19),(65,19),(64,31),(71,20),(75,20),(73,32),(78,31)],
            [(1,51),(12,50),(23,50)], [(37,49),(57,48),(77,47)]
        ])
        let route = note("Trail sketch", "#BEEB98", [
            [(2,41),(18,19),(35,40),(52,10),(78,38)], [(46,22),(51,25),(55,20),(60,22)],
            [(0,47),(14,44),(33,46),(52,40),(75,41)], [(28,69),(45,59),(48,55),(33,53),(41,49)]
        ])
        store.library = Library(notebooks: [groceries, route, meeting, sketch], folders: ["Quick Notes"],
                                closedStickySlots: ClosedStickySlots(top: activeID))
        store.saveNow()
    }
}

struct FocusedClosedCover: View {
    @ObservedObject var store: NotebookStore
    @State private var testRotated = false

    var body: some View {
        if let format = ProcessInfo.processInfo.environment["STILL_FOCUSED_COVER_FORMAT"] {
            let landscape = (format == "landscape") != testRotated
            let ratio: CGFloat = landscape ? 1280.0 / 900.0 : 900.0 / 1280.0
            GeometryReader { screen in
                let width = min(screen.size.width, screen.size.height * ratio)
                GeometryReader { paper in
                    let rect = paper.frame(in: .global)
                    let measurement = [rect.minX, rect.minY, rect.width, rect.height].map { String(Double($0)) }.joined(separator: ",")
                    ClosedStickyStack(store: store)
                        .frame(width: paper.size.width, height: paper.size.height)
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("focused-closed-viewport")
                        // AX groups include descendant shadows and offscreen scroll content. Use the real layout instead.
                        .accessibilityValue(measurement)
                }
                    .frame(width: width, height: width / ratio)
                    .clipped()
                    .position(x: screen.size.width / 2, y: screen.size.height / 2)
                    .overlay(alignment: .bottomLeading) {
                        // The Duo reserves the upper-right rail for system controls.
                        // Keep the simulator-only rotation target in our window at the foot of the cover.
                        Button { testRotated.toggle() } label: {
                            Color.clear.frame(width: 32, height: 30).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Rotate simulator cover")
                        .accessibilityIdentifier("focused-rotate-cover")
                        .accessibilityValue(landscape ? "Landscape" : "Portrait")
                        .padding(.leading, 10)
                        .padding(.bottom, 17)
                    }
            }
            .ignoresSafeArea()
        } else {
            ClosedStickyStack(store: store)
        }
    }
}
#endif
