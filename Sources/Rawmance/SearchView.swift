import SwiftUI
import AppKit
import RawmanceCore

/// Finds photos by the text in them (race bib numbers, shirts, signs, …). Text is read on this
/// Mac with Apple's text recognition, once per photo, and cached; later searches are instant.
@MainActor @Observable
final class SearchModel {
    static let shared = SearchModel()

    struct Hit: Identifiable {
        let url: URL
        let aspect: Double
        let matches: [TextSearch.Match]
        var id: URL { url }
        var exact: Bool { matches.contains(where: \.exact) }
        var bestConfidence: Float { matches.map(\.item.confidence).max() ?? 0 }
        var summary: String {
            var seen = Set<String>()
            return matches.map(\.item.text).filter { seen.insert($0).inserted }.prefix(3).joined(separator: " · ")
        }
    }

    var query = ""
    /// The query the current results are for.
    private(set) var searched = ""
    var thorough = false
    private(set) var hits: [Hit] = []
    private(set) var isIndexing = false
    private(set) var done = 0
    private(set) var total = 0
    private(set) var unreadable = 0
    private var task: Task<Void, Never>?
    /// Photos already looked at for the current search.
    private var checked = Set<URL>()

    var sortedHits: [Hit] {
        hits.sorted { a, b in
            if a.exact != b.exact { return a.exact }
            if a.bestConfidence != b.bestConfidence { return a.bestConfidence > b.bestConfidence }
            return a.url.path.localizedStandardCompare(b.url.path) == .orderedAscending
        }
    }

    /// Searches `urls`: photos already read match at once, the others are read now (results stream in).
    func search(_ urls: [URL], width: Int) {
        let terms = TextSearch.terms(query)
        guard !terms.isEmpty else { return }
        searched = query
        run(urls, width: width, terms: terms)
    }

    /// Reads every photo now, so later searches are instant.
    func indexAll(_ urls: [URL], width: Int) {
        searched = ""
        run(urls, width: width, terms: [])
    }

    private func run(_ urls: [URL], width: Int, terms: [String]) {
        stop()
        hits = []; checked = []; done = 0; unreadable = 0
        let thorough = self.thorough
        let index = TextIndex.shared

        // Instant pass over what's already indexed.
        var pending: [URL] = []
        for u in urls {
            if let e = index.entry(for: u, thorough: thorough) { consider(u, e, terms) } else { pending.append(u) }
        }
        total = urls.count
        done = urls.count - pending.count
        guard !pending.isEmpty else { return }

        isIndexing = true
        task = Task { [weak self] in
            await withTaskGroup(of: (URL, TextIndexEntry?).self) { group in
                var next = 0
                func start() {
                    guard next < pending.count else { return }
                    let u = pending[next]; next += 1
                    group.addTask(priority: .userInitiated) {
                        (u, Task.isCancelled ? nil : index.text(for: u, thorough: thorough))
                    }
                }
                for _ in 0..<max(1, width) { start() }
                while let (u, e) = await group.next() {
                    guard let self, !Task.isCancelled else { group.cancelAll(); break }
                    if let e { self.consider(u, e, terms) } else { self.unreadable += 1 }
                    self.done += 1
                    start()
                }
            }
            index.save()
            self?.isIndexing = false
        }
    }

    private func consider(_ url: URL, _ e: TextIndexEntry, _ terms: [String]) {
        guard checked.insert(url).inserted, !terms.isEmpty else { return }
        let m = terms.flatMap { TextSearch.matches($0, in: e.items) }
        if !m.isEmpty { hits.append(Hit(url: url, aspect: e.aspect, matches: m)) }
    }

    func stop() {
        task?.cancel(); task = nil
        isIndexing = false
    }
}

struct SearchView: View {
    @Binding var previewURL: URL?
    @Environment(AppModel.self) private var model
    @Environment(EditModel.self) private var editor
    @State private var search = SearchModel.shared
    @State private var selection: Set<URL> = []
    @State private var zoomed: SearchModel.Hit?
    @FocusState private var fieldFocused: Bool

    private var photos: [URL] { model.results.map(\.url) }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
        }
        .onAppear { fieldFocused = true }
        .onChange(of: model.folder) { _, _ in search.stop(); selection = [] }
        .sheet(item: $zoomed) { hit in
            SearchZoomSheet(hits: search.sortedHits, current: hit.url, zoomed: $zoomed)
        }
    }

    private var header: some View {
        @Bindable var search = search
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: "text.magnifyingglass").foregroundStyle(.secondary)
                TextField("Search", text: $search.query,
                          prompt: Text("Text or number in the photo, e.g. 11584  (several: 11584, 2033)"))
                    .textFieldStyle(.roundedBorder)
                    .font(.title3)
                    .focused($fieldFocused)
                    .onSubmit { run() }
                Button("Search") { run() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(TextSearch.terms(search.query).isEmpty || photos.isEmpty)
                Toggle("Find small text (slower)", isOn: $search.thorough)
                    .toggleStyle(.checkbox).fixedSize()
                    .help("Reads the full-resolution photo and each quarter of it separately: finds bib numbers of runners far away or in a crowd. About 5× slower the first time.")
            }
            HStack(spacing: 10) {
                if search.isIndexing {
                    ProgressView(value: Double(search.done), total: Double(max(search.total, 1)))
                        .frame(maxWidth: 260)
                    Text("Reading text in photos… \(search.done) / \(search.total)").monospacedDigit()
                    Button("Stop") { search.stop() }
                } else if photos.isEmpty {
                    Text(model.folder == nil ? "Choose a folder and scan it first." : "Scan the folder first (⌘R), then search.")
                } else if search.searched.isEmpty {
                    Text("Text is read on this Mac the first time you search (then cached), so the first search of a big shoot takes a while; matches appear as they are found.")
                } else {
                    Text("\(search.hits.count) photo\(search.hits.count == 1 ? "" : "s") with “\(search.searched)” in \(search.total) photos"
                         + (search.unreadable > 0 ? " · \(search.unreadable) couldn't be read" : ""))
                }
                Spacer()
                if !search.isIndexing && !photos.isEmpty {
                    Button("Read All Photos Now") { search.indexAll(photos, width: width) }
                        .help("Reads the text in every photo in advance, so searches are instant")
                }
            }
            .font(.callout).foregroundStyle(.secondary)
        }
        .padding(12)
    }

    @ViewBuilder private var content: some View {
        let hits = search.sortedHits
        if hits.isEmpty {
            VStack(spacing: 8) {
                Image(systemName: "text.magnifyingglass").font(.system(size: 44)).foregroundStyle(.tertiary)
                if !search.searched.isEmpty && !search.isIndexing {
                    Text("No photos found with “\(search.searched)”.").font(.headline)
                    Text("Try part of the number, or turn on “Find small text” for distant or tiny text.")
                        .foregroundStyle(.secondary)
                } else {
                    Text("Find photos by bib number, name, shirt or sign text.").foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(spacing: 0) {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 230), spacing: 12)], spacing: 12) {
                        ForEach(hits) { hit in
                            SearchHitCard(hit: hit, selected: selection.contains(hit.url),
                                          onToggle: { toggle(hit.url) },
                                          onOpen: { zoomed = hit },
                                          onPreview: { previewURL = hit.url },
                                          onEdit: { autoEdit(targets(for: hit.url)) },
                                          onCopy: { copy(targets(for: hit.url)) })
                        }
                    }
                    .padding(12)
                }
                Divider()
                actionBar(hits)
            }
        }
    }

    private func actionBar(_ hits: [SearchModel.Hit]) -> some View {
        let chosen = selection.isEmpty ? hits.map(\.url) : hits.map(\.url).filter(selection.contains)
        let label = selection.isEmpty ? "All \(chosen.count)" : "\(chosen.count) Selected"
        return HStack(spacing: 10) {
            Button(selection.count == hits.count ? "Select None" : "Select All") {
                selection = selection.count == hits.count ? [] : Set(hits.map(\.url))
            }
            Spacer()
            Button { autoEdit(chosen) } label: { Label("Auto Edit \(label)", systemImage: "wand.and.stars") }
                .disabled(editor.isRunning)
            Button { copy(chosen) } label: { Label("Copy \(label) to Folder…", systemImage: "folder.badge.plus") }
            Button { NSWorkspace.shared.activateFileViewerSelecting(chosen) } label: {
                Label("Reveal in Finder", systemImage: "magnifyingglass")
            }
        }
        .lineLimit(1)
        .padding(.horizontal, 12).padding(.vertical, 8)
    }

    private var width: Int { max(2, min(6, model.parallelReads)) }

    private func run() {
        guard !TextSearch.terms(search.query).isEmpty, !photos.isEmpty else { return }
        selection = []
        search.search(photos, width: width)
    }

    private func toggle(_ u: URL) {
        if selection.contains(u) { selection.remove(u) } else { selection.insert(u) }
    }

    /// The selection when `url` is part of it, otherwise just `url`.
    private func targets(for url: URL) -> [URL] {
        selection.contains(url) ? search.sortedHits.map(\.url).filter(selection.contains) : [url]
    }

    private func autoEdit(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        model.addToEdit(urls)
        editor.autoEdit(urls, root: model.folder, overrides: editor.overrides(for: urls))
        model.editFocus = urls.first
        model.mode = .edit
    }

    /// Copies the original files (and their XMP sidecars) into a folder, e.g. one per runner.
    private func copy(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true
        p.prompt = "Copy Here"
        p.message = "Copy \(urls.count) original photo\(urls.count == 1 ? "" : "s") into this folder"
        guard p.runModal() == .OK, let dest = p.url else { return }
        let fm = FileManager.default
        var failed: [String] = []
        for u in urls {
            var files = [u]
            let xmp = XMPWriter.sidecarURL(for: u)
            if fm.fileExists(atPath: xmp.path) { files.append(xmp) }
            for f in files {
                let target = dest.appendingPathComponent(f.lastPathComponent)
                if fm.fileExists(atPath: target.path) { continue }
                do { try fm.copyItem(at: f, to: target) } catch { failed.append(f.lastPathComponent) }
            }
        }
        if !failed.isEmpty {
            model.errorMessage = "Couldn't copy \(failed.count) file(s):\n" + failed.prefix(10).joined(separator: "\n")
        } else {
            NSWorkspace.shared.activateFileViewerSelecting([dest])
        }
    }
}

/// Photo with the matching text outlined.
private struct HighlightedPhoto: View {
    let url: URL
    let aspect: Double
    let boxes: [CGRect]
    var maxPixel = 480
    var lineWidth: CGFloat = 2

    var body: some View {
        ThumbnailView(url: url, maxPixel: maxPixel)
            .aspectRatio(aspect, contentMode: .fit)
            .overlay {
                GeometryReader { g in
                    ForEach(Array(boxes.enumerated()), id: \.offset) { _, b in
                        let pad = 0.25 * max(b.width * g.size.width, b.height * g.size.height, 8)
                        RoundedRectangle(cornerRadius: 3)
                            .strokeBorder(Color.yellow, lineWidth: lineWidth)
                            .shadow(color: .black.opacity(0.8), radius: 1)
                            .frame(width: b.width * g.size.width + 2 * pad, height: b.height * g.size.height + 2 * pad)
                            .position(x: b.midX * g.size.width, y: b.midY * g.size.height)
                    }
                }
                .allowsHitTesting(false)
            }
    }
}

private struct SearchHitCard: View {
    let hit: SearchModel.Hit
    let selected: Bool
    let onToggle: () -> Void
    let onOpen: () -> Void
    let onPreview: () -> Void
    let onEdit: () -> Void
    let onCopy: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .topLeading) {
                HighlightedPhoto(url: hit.url, aspect: hit.aspect, boxes: hit.matches.map(\.item.box))
                    .frame(maxWidth: .infinity).frame(height: 170)
                    .background(.black.opacity(0.85))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.title2).symbolRenderingMode(.palette)
                    .foregroundStyle(.white, selected ? Color.accentColor : .black.opacity(0.35))
                    .padding(6)
            }
            .contentShape(Rectangle())
            .onTapGesture(count: 2, perform: onOpen)
            .onTapGesture(perform: onToggle)
            HStack(spacing: 6) {
                Text(hit.url.lastPathComponent).font(.callout).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 2)
                if !hit.exact {
                    Text("partial").font(.caption2).foregroundStyle(.orange)
                        .help("The text contains the search, or was read less clearly")
                }
                Button(action: onOpen) { Image(systemName: "plus.magnifyingglass") }
                    .buttonStyle(.borderless).help("Zoom in on the match")
            }
            Text(hit.summary).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 2))
        .contextMenu {
            Button("Zoom In on Match") { onOpen() }
            Button("Open Preview") { onPreview() }
            Divider()
            Button("Auto Edit") { onEdit() }
            Button("Copy to Folder…") { onCopy() }
            Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([hit.url]) }
        }
    }
}

/// Large view of one match, with a close-up of the matched text; ← / → step through the matches.
private struct SearchZoomSheet: View {
    let hits: [SearchModel.Hit]
    @State var current: URL
    @Binding var zoomed: SearchModel.Hit?
    @State private var closeUp: CGImage?

    private var index: Int? { hits.firstIndex { $0.url == current } }
    private var hit: SearchModel.Hit? { index.map { hits[$0] } }

    var body: some View {
        VStack(spacing: 0) {
            if let hit {
                HStack(spacing: 0) {
                    HighlightedPhoto(url: hit.url, aspect: hit.aspect, boxes: hit.matches.map(\.item.box),
                                     maxPixel: 2000, lineWidth: 3)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(.black)
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Close-up").font(.headline)
                        ZStack {
                            if let closeUp {
                                Image(decorative: closeUp, scale: 1).resizable().scaledToFit()
                            } else {
                                ProgressView()
                            }
                        }
                        .frame(width: 260, height: 260).background(.black)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        Text("Found text").font(.headline).padding(.top, 6)
                        ForEach(Array(hit.matches.enumerated()), id: \.offset) { _, m in
                            HStack {
                                Text(m.item.text).font(.body.monospaced()).textSelection(.enabled)
                                Spacer()
                                Text("\(Int(m.item.confidence * 100))%").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                    }
                    .padding(12)
                    .frame(width: 284)
                }
                Divider()
                HStack {
                    Button { step(-1) } label: { Image(systemName: "chevron.left") }
                        .keyboardShortcut(.leftArrow, modifiers: []).disabled((index ?? 0) <= 0)
                    Button { step(1) } label: { Image(systemName: "chevron.right") }
                        .keyboardShortcut(.rightArrow, modifiers: []).disabled((index ?? hits.count) >= hits.count - 1)
                    Text(hit.url.lastPathComponent).font(.headline).lineLimit(1).truncationMode(.middle)
                    Text("\((index ?? 0) + 1) of \(hits.count)").foregroundStyle(.secondary).fixedSize()
                    Spacer()
                    Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([hit.url]) }
                    Button("Close") { zoomed = nil }.keyboardShortcut(.cancelAction)
                }
                .padding(12)
                .task(id: hit.url) { await loadCloseUp(hit) }
            }
        }
        .frame(minWidth: 1000, idealWidth: 1300, minHeight: 650, idealHeight: 850)
    }

    private func step(_ d: Int) {
        guard let index, hits.indices.contains(index + d) else { return }
        current = hits[index + d].url
    }

    /// Crops around the first match from a large rendering of the photo.
    private func loadCloseUp(_ hit: SearchModel.Hit) async {
        closeUp = nil
        guard let box = hit.matches.first?.item.box else { return }
        let url = hit.url
        closeUp = await Task.detached(priority: .userInitiated) { () -> CGImage? in
            guard let img = ImageLoader.thumbnail(url: url, maxPixel: 4000) else { return nil }
            let w = Double(img.width), h = Double(img.height)
            // A square around the text, about 3× its size (bib plus a bit of the runner).
            let side = max(box.width * w, box.height * h) * 3 + 40
            let r = CGRect(x: box.midX * w - side / 2, y: box.midY * h - side / 2, width: side, height: side)
                .intersection(CGRect(x: 0, y: 0, width: w, height: h)).integral
            return img.cropping(to: r)
        }.value
    }
}
