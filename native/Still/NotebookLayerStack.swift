import SwiftUI

extension NotePage {
    func previewOfLayer(_ layer: InkLayer) -> NotePage {
        var ink = layer
        // The swatch identifies the strokes even while their layer is hidden.
        ink.visible = true
        ink.opacity = 1
        return NotePage(id: layer.id, paper: .blank, layers: [ink],
                        geometry: geometry, sizing: sizing, writingHeight: writingHeight)
    }

    var templatePreview: NotePage {
        var paper = displayedPaper
        paper.layers = []
        paper.text = ""
        paper.quickNotes = nil
        paper.attachments = nil
        paper.referenceArtwork?.showsInk = false
        return paper
    }

    var templateTitle: String {
        if imageBackground != nil { return "Image background" }
        if let referenceArtwork, referenceArtwork.showsPaper { return "Original template" }
        if let pdf, originalTemplateVisible != false {
            return originalTemplateVisible == nil ? "PDF · page \(pdf.index + 1)" : "Original template"
        }
        if background != nil { return "Image background" }
        return originalTemplateVisible == false ? Paper.blank.title : paper.title
    }
}

struct NotebookLayerStack: View {
    let page: NotePage
    let bookID: UUID
    let assets: URL
    let warm: Bool
    let selectedID: UUID?
    let readOnly: Bool
    let select: (InkLayer) -> Void
    let toggleVisibility: (InkLayer) -> Void
    let add: () -> Void
    let manage: () -> Void
    let choosePaper: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Layers").font(.headline)
                Spacer()
                Button(action: manage) { Image(systemName: "slider.horizontal.3").frame(width: 44, height: 44) }
                    .accessibilityLabel("Manage layers")
                Button(action: add) { Image(systemName: "plus").frame(width: 44, height: 44) }
                    .accessibilityLabel("Add ink layer")
                    .disabled(readOnly || page.layers.count >= 100)
            }.padding(.horizontal, 12)
            Divider()
            ScrollView {
                LazyVStack(spacing: 3) {
                    ForEach(page.layers.reversed()) { layer in
                        let chosen = selectedID == layer.id
                        HStack(spacing: 0) {
                            Button { select(layer) } label: {
                                HStack(spacing: 9) {
                                    swatch(page.previewOfLayer(layer))
                                    Text(layer.name).font(.subheadline).lineLimit(2)
                                    Spacer(minLength: 2)
                                    if chosen { Image(systemName: "checkmark").font(.caption.bold()) }
                                    if layer.locked { Image(systemName: "lock.fill").font(.caption2) }
                                }
                                .padding(.leading, 6).frame(minHeight: 50).contentShape(Rectangle())
                            }
                            .accessibilityLabel(layer.name)
                            .accessibilityAddTraits(chosen ? .isSelected : [])
                            Button { toggleVisibility(layer) } label: {
                                Image(systemName: layer.visible ? "eye" : "eye.slash").frame(width: 44, height: 48)
                            }
                            .accessibilityLabel("\(layer.visible ? "Hide" : "Show") \(layer.name)")
                            .disabled(readOnly)
                        }
                        .background(chosen ? Palette.accent.opacity(0.17) : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 8))
                    }
                }.padding(6)
            }
            Divider()
            Button(action: choosePaper) {
                HStack(spacing: 10) {
                    swatch(page.templatePreview)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Template").font(.caption).foregroundStyle(.secondary)
                        Text(page.templateTitle).font(.subheadline).lineLimit(1)
                    }
                    Spacer()
                    if !readOnly { Image(systemName: "chevron.right").font(.caption) }
                }.padding(.horizontal, 12).padding(.vertical, 7).contentShape(Rectangle())
            }
            .accessibilityLabel("Template, \(page.templateTitle)").disabled(readOnly)
        }
        .buttonStyle(.plain).foregroundStyle(Palette.ink)
        .frame(width: 290, height: min(366, 115 + CGFloat(page.layers.count) * 54))
        .background(Palette.paper)
    }

    private func swatch(_ sample: NotePage) -> some View {
        LibraryPageThumbnail(bookID: bookID, page: sample, assets: assets, warm: warm)
            .frame(width: 64, height: 42)
            .background(Palette.muted.opacity(0.1), in: RoundedRectangle(cornerRadius: 4))
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Palette.muted.opacity(0.25)))
            .accessibilityHidden(true)
    }
}
