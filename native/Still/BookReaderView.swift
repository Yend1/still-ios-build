import SwiftUI

enum ReadingTheme: String, CaseIterable, Identifiable {
    case paper = "Paper"
    case white = "White"
    case night = "Night"
    var id: Self { self }
    var background: UIColor {
        switch self {
        case .paper: return UIColor(hex: "#F9F6EE")
        case .white: return .white
        case .night: return UIColor(hex: "#222420")
        }
    }
    var ink: Color { self == .night ? Color(uiColor: UIColor(hex: "#E9E8DE")) : Palette.ink }
    var webValue: String { rawValue.lowercased() }
}

enum ReadingFont: String, CaseIterable, Identifiable {
    case serif = "Serif"
    case sans = "Sans serif"
    case mono = "Monospaced"
    var id: Self { self }
    var webValue: String {
        switch self {
        case .serif: return "serif"
        case .sans: return "sans"
        case .mono: return "mono"
        }
    }
}

enum ReadingTool: String, Codable, CaseIterable, Identifiable {
    case highlight, underline, pen, erase, off
    var id: Self { self }
    var title: String {
        switch self {
        case .highlight: return "Highlight"
        case .underline: return "Underline"
        case .pen: return "Pen"
        case .erase: return "Eraser"
        case .off: return "Off"
        }
    }
}

enum ReadingPageFit: String, CaseIterable {
    case whole = "Fit whole page"
    case fill = "Fill screen and pan"
}

struct ReadingOptions: Equatable {
    var theme: ReadingTheme
    var font: ReadingFont
    var fontSize: Double
    var lineHeight: Double
    var margin: Double
    var tool: ReadingTool
    var pageFit: ReadingPageFit = .whole
}

struct ReadingCommand: Identifiable {
    enum Action {
        case turn(Int)
        case jump(ReadingPosition, anchor: String? = nil)
    }
    var id = UUID()
    let action: Action
}

struct ReadingChapter: Decodable, Identifiable {
    let title: String
    let section: Int
    let anchor: String
    let depth: Int
    var id: String { "\(section)#\(anchor)#\(title)" }
}

enum ReadingPageLayout: String, CaseIterable, Identifiable {
    case automatic = "Automatic"
    case single = "Single page"
    case spread = "Two pages"

    var id: Self { self }
}

struct BookReaderView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scene
    @AppStorage(ReadingSyncService.pairingKey) private var readingSyncCode = ""
    @State private var readingSyncRefresh = UUID()
    @ObservedObject var shelf: Bookshelf
    let book: ReadingBook
    @State private var rainOwner = UUID()
    @AppStorage("still.books.theme") private var theme = ReadingTheme.paper
    @AppStorage("still.books.font") private var font = ReadingFont.serif
    @AppStorage("still.books.fontSize") private var fontSize = 21.0
    @AppStorage("still.books.lineHeight") private var lineHeight = 1.5
    @AppStorage("still.books.margin") private var margin = 26.0
    @AppStorage("still.books.textTool") private var textTool = ReadingTool.highlight
    @AppStorage("still.books.fixedTool") private var fixedTool = ReadingTool.highlight
    @AppStorage("still.books.autoRain") private var autoRain = false
    @AppStorage("still.books.rainVolume") private var rainVolume = 0.45
    @State private var rainEnabled = false
    @AppStorage("still.books.pageFit") private var pageFit = ReadingPageFit.whole
    @State private var controls = false
    @State private var appearance = false
    @State private var pageLayout = ReadingPageLayout.automatic
    @State private var navigation = false
    @State private var showingSearch = false
    @State private var textSearch: BookSearchSource?
    @State private var pageNumber = ""
    @State private var ready = false
    @State private var outline: [ReadingChapter] = []
    @State private var command: ReadingCommand?
    @State private var readError: String?

    private var current: ReadingBook { shelf.book(book.id) ?? book }
    private var isText: Bool { book.format == .epub || book.format == .txt }
    private var searchSource: BookSearchSource? { book.format == .pdf ? .pdf(shelf.source(book)) : textSearch }
    private var options: ReadingOptions {
        ReadingOptions(theme: theme, font: font, fontSize: fontSize, lineHeight: lineHeight,
                       margin: margin, tool: isText ? textTool : fixedTool, pageFit: pageFit)
    }

    var body: some View {
        Group {
            if isText {
                FlowBookPages(shelf: shelf, book: book, options: options, command: command, syncRefresh: readingSyncRefresh,
                              positionChanged: savePosition, toggleControls: toggleControls, readingGesture: { controls = false },
                              outlineChanged: { outline = $0 }, searchAvailable: { textSearch = $0 },
                              onError: { readError = $0; controls = true })
            } else {
                FixedBookPages(shelf: shelf, book: book, options: options, layout: pageLayout, command: command,
                               positionChanged: savePosition, toggleControls: toggleControls, readingGesture: { controls = false })
            }
        }
        .ignoresSafeArea(.container)
        .statusBarHidden(!controls)
        .persistentSystemOverlays(controls ? .automatic : .hidden)
        .background(Color(uiColor: theme.background).ignoresSafeArea())
        .overlay(alignment: .top) { if controls { topControls.padding(.horizontal, 14).padding(.top, 4) } }
        .overlay(alignment: .bottom) { if controls { bottomControls.padding(.horizontal, 14).padding(.bottom, 4) } }
        .sheet(isPresented: $appearance) { readingSettings }
        .sheet(isPresented: $navigation) { bookmarksAndChapters }
        .sheet(isPresented: $showingSearch) {
            if let searchSource {
                BookSearchView(format: book.format, source: searchSource) { selected in
                    showingSearch = false
                    jump(to: selected)
                }
            }
        }
        .overlay {
            if let readError, !ready {
                VStack {
                    Button("Back to Books") { dismiss() }
                    ContentUnavailableView("Couldn’t open this book", systemImage: "book.closed", description: Text(readError))
                }.padding(.horizontal)
            } else if !ready {
                ProgressView("Opening \(book.title)…").padding().background(.regularMaterial, in: Capsule())
            }
        }
        .alert("Books", isPresented: Binding(get: { ready && (readError != nil || shelf.error != nil) },
                                              set: { if !$0 { readError = nil; shelf.error = nil } })) {
            Button("OK") { readError = nil; shelf.error = nil }
        } message: { Text(readError ?? shelf.error ?? "") }
        .onAppear { rainEnabled = autoRain }
        .onDisappear { rainEnabled = false; RainPlayback.shared.stop(for: rainOwner) }
        .task(id: rainEnabled && scene == .active) {
            if rainEnabled && scene == .active {
                do { try RainPlayback.shared.play(for: rainOwner, volume: rainVolume) }
                catch is CancellationError {}
                catch { readError = error.localizedDescription; rainEnabled = false }
            } else { RainPlayback.shared.stop(for: rainOwner) }
        }
        .onChange(of: rainVolume) { _, volume in RainPlayback.shared.setVolume(volume, for: rainOwner) }
        .task(id: scene == .active && book.format == .epub && !readingSyncCode.isEmpty) {
            guard scene == .active, book.format == .epub, !readingSyncCode.isEmpty else { return }
            while !Task.isCancelled {
                readingSyncRefresh = UUID()
                do { try await Task.sleep(for: .seconds(15)) }
                catch { return }
            }
        }
    }

    private var topControls: some View {
        HStack(spacing: 2) {
            Button { dismiss() } label: { icon("chevron.left", "Back to Books") }
            Text(current.title).font(.system(size: 16, weight: .medium, design: .serif)).lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 4)
            Button(action: toggleBookmark) {
                icon(isBookmarked ? "bookmark.fill" : "bookmark", isBookmarked ? "Remove bookmark" : "Bookmark this page")
            }
            .disabled(!ready)
            Button {
                if !isText { pageNumber = String(current.position.section + 1) }
                navigation = true
            } label: { icon("list.bullet", "Bookmarks and chapters") }
            if book.format != .cbz {
                Button { showingSearch = true } label: { icon("magnifyingglass", "Find in book") }
                    .disabled(!ready || searchSource == nil)
            }
            Button { appearance = true } label: { icon("textformat", "Reading settings") }
        }
        .buttonStyle(.plain)
        .foregroundStyle(theme.ink)
        .padding(.horizontal, 4)
        .background(Color(uiColor: theme.background).opacity(0.96), in: Capsule())
        .overlay { Capsule().strokeBorder(theme.ink.opacity(0.13)) }
    }

    private var bottomControls: some View {
        HStack {
            Button { turn(book.rightToLeft ? 1 : -1) } label: {
                icon("chevron.left", book.rightToLeft ? "Next page" : "Previous page")
            }
            Spacer()
            Text(progress)
                .font(.caption.monospacedDigit())
                .accessibilityIdentifier("reader-progress")
            Spacer()
            Button { turn(book.rightToLeft ? -1 : 1) } label: {
                icon("chevron.right", book.rightToLeft ? "Previous page" : "Next page")
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(theme.ink)
        .padding(.horizontal, 4)
        .background(Color(uiColor: theme.background).opacity(0.96), in: Capsule())
        .overlay { Capsule().strokeBorder(theme.ink.opacity(0.13)) }
        .disabled(!ready)
    }

    private func icon(_ symbol: String, _ label: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 17, weight: .medium))
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
            .accessibilityLabel(label)
    }

    private var progress: String {
        isText ? current.fraction.formatted(.percent.precision(.fractionLength(0)))
            : "\(current.position.section + 1) of \(book.pageCount)"
    }

    private var isBookmarked: Bool { current.bookmarks.contains { $0.position == current.position } }

    private var pencilToolPicker: some View {
        let selection: Binding<ReadingTool> = isText ? $textTool : $fixedTool
        let available: [ReadingTool] = isText ? [.highlight, .underline, .erase, .off] : [.highlight, .pen, .erase, .off]
        return Picker("Tool", selection: selection) {
            ForEach(available) { tool in Text(tool.title).tag(tool) }
        }
    }

    private var readingSettings: some View {
        NavigationStack {
            Form {
                Section("Reading") {
                    Picker("Appearance", selection: $theme) {
                        ForEach(ReadingTheme.allCases) { Text($0.rawValue).tag($0) }
                    }
                    if book.format != .txt {
                        Picker("Page size", selection: $pageFit) {
                            ForEach(ReadingPageFit.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }
                    }
                    if isText {
                        Picker("Font", selection: $font) {
                            ForEach(ReadingFont.allCases) { Text($0.rawValue).tag($0) }
                        }
                        Stepper("Text size \(Int(fontSize))", value: $fontSize, in: 14...46)
                        Stepper("Line spacing \(lineHeight.formatted(.number.precision(.fractionLength(1))))",
                                value: $lineHeight, in: 1.1...2.3, step: 0.1)
                        Stepper("Margins \(Int(margin))", value: $margin, in: 12...60, step: 4)
                    } else {
                        Picker("Page layout", selection: $pageLayout) {
                            ForEach(ReadingPageLayout.allCases) { Text($0.rawValue).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .accessibilityIdentifier("reader-page-layout")
                    }
                }
                Section("Apple Pencil") {
                    pencilToolPicker
                    if isText && textTool == .erase {
                        Text("Tap a highlight or underline with the Pencil to erase it.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                Section("Rain") {
                    Toggle("Play rain now", isOn: $rainEnabled)
                    Toggle("Start when opening a book", isOn: $autoRain)
                    Slider(value: $rainVolume, in: 0...1) { Text("Rain volume") }
                }
            }
            .navigationTitle("Reading Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { appearance = false } } }
        }
        .tint(Palette.accent)
    }

    private var bookmarksAndChapters: some View {
        NavigationStack {
            List {
                if !isText {
                    Section {
                        HStack {
                            TextField("Page number", text: $pageNumber)
                                .keyboardType(.numberPad)
                                .accessibilityIdentifier("reader-page-number")
                            Button("Go") {
                                guard let targetPage else { return }
                                jump(to: ReadingPosition(section: targetPage - 1))
                            }
                            .buttonStyle(.borderless)
                            .disabled(targetPage == nil || !ready)
                        }
                    } header: {
                        Text("Go to page")
                    } footer: {
                        Text("Pages 1–\(book.pageCount)")
                    }
                }
                Section("Bookmarks") {
                    if current.bookmarks.isEmpty { Text("Use the bookmark button to save your place.").foregroundStyle(.secondary) }
                    ForEach(current.bookmarks) { mark in
                        Button {
                            jump(to: mark.position)
                        } label: {
                            Label(isText ? mark.fraction.formatted(.percent.precision(.fractionLength(0)))
                                  : "Page \(mark.position.section + 1)", systemImage: "bookmark")
                        }
                        .swipeActions {
                            Button("Delete", role: .destructive) {
                                shelf.edit(book.id) { $0.bookmarks.removeAll { $0.id == mark.id } }
                            }
                        }
                    }
                }
                if !outline.isEmpty {
                    Section("Contents") {
                        ForEach(outline) { chapter in
                            Button(chapter.title) {
                                jump(to: ReadingPosition(section: chapter.section), anchor: chapter.anchor)
                            }
                            .padding(.leading, CGFloat(min(4, chapter.depth)) * 12)
                        }
                    }
                }
            }
            .navigationTitle("Bookmarks and Contents")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { navigation = false } } }
        }
        .tint(Palette.accent)
    }

    private var targetPage: Int? {
        guard let page = Int(pageNumber.trimmingCharacters(in: .whitespacesAndNewlines)),
              (1...book.pageCount).contains(page) else { return nil }
        return page
    }

    private func jump(to position: ReadingPosition, anchor: String? = nil) {
        command = ReadingCommand(action: .jump(position, anchor: anchor))
        navigation = false
    }

    private func turn(_ delta: Int) { command = ReadingCommand(action: .turn(delta)) }

    private func toggleControls() { withAnimation(.easeInOut(duration: 0.16)) { controls.toggle() } }

    private func savePosition(_ position: ReadingPosition, _ fraction: Double) {
        let first = !ready
        ready = true
        guard first || current.position != position || current.fraction != fraction else { return }
        shelf.edit(book.id) {
            $0.position = position
            $0.fraction = min(1, max(0, fraction))
            $0.lastRead = .now
        }
    }

    private func toggleBookmark() {
        let position = current.position
        shelf.edit(book.id) {
            if let index = $0.bookmarks.firstIndex(where: { $0.position == position }) {
                $0.bookmarks.remove(at: index)
            } else {
                $0.bookmarks.append(ReadingBookmark(position: position, fraction: $0.fraction))
            }
        }
    }
}
