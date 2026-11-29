#if DEBUG && targetEnvironment(simulator)
import Foundation

enum FocusedNotebookFixture {
    static let runID: UUID? = {
        let process = ProcessInfo.processInfo
        guard process.arguments.contains("--focused-notebook-tests"),
              let value = process.environment["STILL_FOCUSED_RUN"] else { return nil }
        return UUID(uuidString: value)
    }()

    @MainActor static func store(for runID: UUID) -> NotebookStore {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("StillFocusedTests", isDirectory: true)
            .appendingPathComponent(runID.uuidString, isDirectory: true)
        let store = NotebookStore(root: directory, seed: false)
        if store.notebook(runID) == nil {
            let source = Notebook(id: runID, title: "Index", pages: [.devicePaper(.ruled), .devicePaper(.ruled)])
            let target = Notebook(title: "Project notes", lastPage: 1,
                                  pages: [.devicePaper(.ruled), .devicePaper(.ruled), .devicePaper(.ruled)])
            store.library = Library(notebooks: [source, target], folders: [], folderNodes: [])
            store.saveNow()
        }
        return store
    }
}
#endif
