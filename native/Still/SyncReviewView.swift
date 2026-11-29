import SwiftUI
import UIKit

/// Attach the presentation to the Settings screen, not a lazily realized form
/// section. A review may become ready while that section is off screen.
struct SyncReviewPresentation: ViewModifier {
    @ObservedObject var controller: NotebookSyncController
    func body(content: Content) -> some View {
        content.sheet(item: $controller.review) { review in
            SyncReviewView(controller: controller, review: review)
        }
    }
}

struct SyncReviewView: View {
    @ObservedObject var controller: NotebookSyncController
    let review: SyncReview
    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(review.reason)
                    Text("Nothing has replaced your local notebooks. Compare the saved pages below. Keeping both retains your notebooks and adds separate copies of differing versions.")
                        .foregroundStyle(.secondary)
                }
                Section("Compare notebooks") {
                    if review.notebooks.isEmpty { Text("No notebooks. Review the folder differences below.") }
                    ForEach(Array(review.notebooks.enumerated()), id: \.element.id) { index, notebook in
                        NavigationLink {
                            SyncReviewNotebookView(controller: controller, notebook: notebook)
                        } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(notebook.title).font(.headline)
                                if let version = notebook.versionLabel { Text(version).font(.caption).foregroundStyle(.secondary) }
                                Text(notebook.summary).font(.subheadline).foregroundStyle(.secondary)
                            }.padding(.vertical, 4)
                        }.accessibilityIdentifier("sync-review-book-\(index)")
                    }
                }
                if !review.folderChanges.isEmpty {
                    Section("Folder differences") {
                        ForEach(Array(review.folderChanges.enumerated()), id: \.offset) { _, change in Text(change).font(.subheadline) }
                    }
                }
                Section {
                    Button("Keep both versions and sync") { controller.syncNow(approvedHeads: review.heads) }
                        .accessibilityIdentifier("sync-keep-both")
                }
            }
            .navigationTitle("Review sync")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Later") { controller.review = nil } } }
        }
    }
}

private struct SyncReviewNotebookView: View {
    @ObservedObject var controller: NotebookSyncController
    let notebook: SyncReview.NotebookSummary
    var body: some View {
        List {
            Section {
                Text(notebook.summary).font(.headline)
                if let title = notebook.localTitle { LabeledContent("This device", value: "\(title) · \(notebook.localPageCount) pages\(notebook.localInTrash ? " · In Trash" : "")") }
                if let title = notebook.remoteTitle { LabeledContent("Sync folder", value: "\(title) · \(notebook.remotePageCount) pages\(notebook.remoteInTrash ? " · In Trash" : "")") }
                if !notebook.changes.isEmpty { Text(notebook.changes.joined(separator: " · ")).foregroundStyle(.secondary) }
            }
            Section("Saved pages") {
                ForEach(Array(notebook.pageDifferences.enumerated()), id: \.element.id) { index, page in
                    NavigationLink {
                        SyncReviewPageView(controller: controller, difference: page)
                    } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(page.title)
                            Text(page.summary).font(.caption).foregroundStyle(.secondary)
                        }.padding(.vertical, 3)
                    }.accessibilityIdentifier("sync-review-page-\(index)")
                }
            }
        }.navigationTitle(notebook.title).navigationBarTitleDisplayMode(.inline)
    }
}

private struct SyncReviewPageView: View {
    @ObservedObject var controller: NotebookSyncController
    let difference: SyncReview.PageDifference
    @State private var local: SyncReviewPreview?
    @State private var remote: SyncReviewPreview?
    @State private var error: String?
    @State private var loaded = false
    @State private var inspected: Inspection?
    private struct Inspection: Identifiable {
        let id = UUID()
        let title: String
        let preview: SyncReviewPreview
    }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Text(difference.summary).font(.headline)
                Text("These are the versions captured for this review. Tap a page to zoom. Previews cannot change your notes.")
                    .font(.subheadline).foregroundStyle(.secondary)
                if let error { ContentUnavailableView("Preview unavailable", systemImage: "doc", description: Text(error)) }
                else if !loaded { ProgressView("Opening saved pages…").padding() }
                else {
                    card("This device", version: difference.local, preview: local, identifier: "sync-preview-local")
                    card("Sync folder", version: difference.remote, preview: remote, identifier: "sync-preview-remote")
                }
            }.padding(20)
        }
        .background(Palette.paper)
        .navigationTitle(difference.title).navigationBarTitleDisplayMode(.inline)
        .task(id: difference.id) {
            do {
                let left = try await load(difference.local)
                let right = try await load(difference.remote)
                try Task.checkCancellation()
                local = left; remote = right; loaded = true
            } catch is CancellationError { }
              catch { self.error = error.localizedDescription }
        }
        .sheet(item: $inspected) { item in
            NavigationStack {
                SyncReviewZoomView(preview: item.preview)
                    .accessibilityLabel("Read-only saved page")
                    .navigationTitle(item.title).navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { inspected = nil } } }
            }
        }
    }
    private func load(_ version: SyncReview.PageVersion?) async throws -> SyncReviewPreview? {
        guard let version else { return nil }
        return try await controller.preview(version)
    }
    @ViewBuilder private func card(_ title: String, version: SyncReview.PageVersion?, preview: SyncReviewPreview?, identifier: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.title3).fontDesign(.serif)
            if let preview, let version {
                Text("Page \(version.position) · \(preview.page.layers.count) layers · \(preview.page.layers.filter { !$0.visible }.count) hidden")
                    .font(.caption).foregroundStyle(.secondary)
                Button { inspected = Inspection(title: title, preview: preview) } label: {
                    PlacementPagePreview(page: preview.page, assets: preview.assets, warm: false)
                        .aspectRatio(preview.page.canvas.aspectRatio, contentMode: .fit)
                        .overlay(Rectangle().stroke(Palette.muted.opacity(0.25), lineWidth: 1))
                        // The UIKit canvas is deliberately noninteractive. Give
                        // its enclosing button a full-page SwiftUI hit region.
                        .contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel("Inspect \(title) page \(version.position)")
                    .accessibilityIdentifier(identifier)
            } else { Text("This page is not in this version.").foregroundStyle(.secondary) }
        }
    }
}

private struct SyncReviewZoomView: View {
    let preview: SyncReviewPreview
    var body: some View { ReadOnlyPageZoomView(page: preview.page,assets: preview.assets) }
}
