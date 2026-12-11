import SwiftUI
import PhotosUI
import ImageIO

struct NotebookCoverPhoto: View {
    let url: URL
    @State private var loaded: (URL, UIImage)?

    var body: some View {
        GeometryReader { proxy in
            if let loaded, loaded.0 == url {
                Image(uiImage: loaded.1).resizable().scaledToFill()
                    .frame(width: proxy.size.width, height: proxy.size.height)
            }
        }.task(id: url, priority: .utility) {
            let source = url
            let image = await Task.detached(priority: .utility) {
                UIImage(contentsOfFile: source.path)?.preparingForDisplay()
            }.value
            if let image, !Task.isCancelled { loaded = (source, image) }
        }
    }
}

struct CoverDraft {
    var color: String
    var design: NotebookCoverDesign
    var page: NotebookCoverPage?
    var photoData: Data?
    var preview: UIImage?
    var loading = false
    var failure: String?

    init(_ book: Notebook? = nil) {
        color = book?.color ?? Palette.covers[0]
        design = book?.coverDesign ?? NotebookCoverDesign()
        page = book?.coverPage
    }

    static func prepare(_ data: Data) throws -> Data {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 900
        ]
        guard data.count <= 25 * 1024 * 1024,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let bytes = UIImage(cgImage: image).jpegData(compressionQuality: 0.87)
        else { throw NotebookStore.StoreError.invalidImage }
        return bytes
    }

    func persist(in assets: URL) throws -> NotebookCoverDesign? {
        var result = design
        if let photoData {
            let name = UUID().uuidString + ".jpg"
            try photoData.write(to: assets.appendingPathComponent(name),
                                options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            result.photo = name
        }
        return result == NotebookCoverDesign() ? nil : result
    }
}

struct NotebookCoverControls: View {
    let title: String
    let assets: URL
    @Binding var draft: CoverDraft
    @State private var selected: PhotosPickerItem?

    var body: some View {
        Section("Library cover") {
            Toggle("Custom cover", isOn: $draft.design.enabled).disabled(draft.loading)
            if !draft.design.enabled {
                Picker("Cover preview", selection: Binding(
                    get: { draft.page ?? .lastVisitedPage }, set: { draft.page = $0 }
                )) {
                    ForEach(NotebookCoverPage.allCases) { Text($0.title).tag($0) }
                }
            }
        }
        if draft.design.enabled {
            Section {
                CoverView(book: Notebook(title: title.isEmpty ? "Untitled notebook" : title,
                                         color: draft.color, coverDesign: draft.design),
                          assets: assets, draft: draft.preview)
                    .frame(width: 144, height: 200).frame(maxWidth: .infinity).padding(.vertical, 14)
            }.listRowBackground(Color.clear)
            Section("Design") {
                if draft.design.photo == nil && draft.preview == nil {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 44), spacing: 3)], spacing: 4) {
                        ForEach(Palette.covers, id: \.self) { hex in
                            Button { draft.color = hex } label: {
                                Circle().fill(Color(hex: hex)).frame(width: 34, height: 34)
                                    .overlay { if draft.color == hex { Image(systemName: "checkmark").foregroundStyle(.white) } }
                                    .frame(width: 44, height: 44).contentShape(Rectangle())
                            }.buttonStyle(.plain).accessibilityLabel("Cover \(hex)")
                                .accessibilityValue(draft.color == hex ? "Selected" : "")
                        }
                    }
                }
                PhotosPicker(selection: $selected, matching: .images) {
                    Label("Choose photo", systemImage: "photo")
                }.disabled(draft.loading)
                .onChange(of: selected) { _, item in
                    guard let item else { return }
                    draft.loading = true
                    draft.failure = nil
                    Task { @MainActor in
                        defer { draft.loading = false; selected = nil }
                        do {
                            guard let data = try await item.loadTransferable(type: Data.self) else {
                                throw NotebookStore.StoreError.invalidImage
                            }
                            let bytes = try await Task.detached(priority: .userInitiated) {
                                try CoverDraft.prepare(data)
                            }.value
                            draft.photoData = bytes
                            draft.preview = UIImage(data: bytes)
                        } catch { draft.failure = error.localizedDescription }
                    }
                }
                if draft.loading { ProgressView("Preparing cover") }
                if draft.design.photo != nil || draft.preview != nil {
                    Button("Remove photo", role: .destructive) {
                        draft.photoData = nil; draft.preview = nil; draft.design.photo = nil
                    }.disabled(draft.loading)
                }
                Toggle("Paper label", isOn: $draft.design.paperLabel)
                if draft.design.paperLabel || (draft.design.photo == nil && draft.preview == nil) {
                    TextField("Cover title", text: $draft.design.inscription,
                              prompt: Text(title.isEmpty ? "Notebook name" : title))
                }
            }
        }
        if let failure = draft.failure { Section { Text(failure).foregroundStyle(.red) } }
    }
}

struct EditNotebookCover: View {
    @ObservedObject var store: NotebookStore
    let book: Notebook
    @State private var editing = false
    @State private var draft = CoverDraft()

    var body: some View {
        Button {
            draft = CoverDraft(book)
            editing = true
        } label: {
            LabeledContent("Cover", value: book.usesCustomCover ? "Custom cover" : (book.coverPage ?? .lastVisitedPage).title)
        }
        .sheet(isPresented: $editing) {
            NavigationStack {
                Form { NotebookCoverControls(title: book.title, assets: store.assets, draft: $draft) }
                    .navigationTitle("Notebook cover").navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("Cancel") { editing = false } }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Save") {
                                do {
                                    let design = try draft.persist(in: store.assets)
                                    store.edit(book.id) {
                                        $0.coverDesign = design
                                        $0.color = draft.color
                                        $0.coverPage = draft.page
                                    }
                                    editing = false
                                } catch { draft.failure = error.localizedDescription }
                            }.disabled(draft.loading)
                        }
                    }
            }
        }
    }
}
