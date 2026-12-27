import SwiftUI
import AppKit
import UniformTypeIdentifiers
import RawmanceCore

struct ComparePair: Identifiable {
    let left: ScannedImage
    let right: ScannedImage
    var id: String { "\(left.url.path)|\(right.url.path)" }
}

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @Environment(EditModel.self) private var editor
    @State private var previewURL: URL?
    @State private var comparePair: ComparePair?
    @State private var selection: Set<URL> = []
    @State private var pendingDelete: [ScannedImage] = []
    @State private var showSplash = true
    @State private var dropTargeted = false
    @State private var infoBanner: String?

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            controlBar
            Divider()
            switch model.mode {
            case .review:
                ReviewView(selection: $selection, previewURL: $previewURL,
                           comparePair: $comparePair, pendingDelete: $pendingDelete)
            case .edit:
                EditView()
            case .search:
                SearchView(previewURL: $previewURL)
            case .align:
                AlignView()
            }
        }
        .toolbar { toolbar }
        .navigationTitle(model.folder?.lastPathComponent ?? "Rawmance")
        .sheet(item: $previewURL) { url in
            PreviewSheet(currentURL: url, previewURL: $previewURL)
                .environment(model).environment(editor)
        }
        .sheet(item: $comparePair) { pair in
            CompareSheet(pair: pair, comparePair: $comparePair)
                .environment(model).environment(editor)
        }
        .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
            guard let first = providers.first else { return false }
            _ = first.loadObject(ofClass: URL.self) { url, _ in
                guard let url else { return }
                var isDir: ObjCBool = false
                let target = (FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue)
                    ? url : url.deletingLastPathComponent()
                Task { @MainActor in
                    model.folder = target
                    model.startScan()
                }
            }
            return true
        }
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [8, 4]))
                    .padding(6)
                    .allowsHitTesting(false)
            }
        }
        .onChange(of: pendingDelete) { _, items in
            // No confirmation: photos disappear now and an Undo bar gives 5 seconds to change your mind.
            guard !items.isEmpty else { return }
            model.delete(items)
            selection.subtract(items.map(\.url))
            pendingDelete = []
        }
        .overlay(alignment: .bottom) { UndoBar().padding(.bottom, 44) }
        .overlay {
            if showSplash {
                SplashView()
                    .transition(.opacity)
                    .onTapGesture { withAnimation(.easeOut(duration: 0.3)) { showSplash = false } }
            }
        }
        .task {
            try? await Task.sleep(for: .milliseconds(1800))
            withAnimation(.easeOut(duration: 0.5)) { showSplash = false }
        }
        .alert("Couldn't move to Trash", isPresented: Binding(
            get: { !model.untrashable.isEmpty }, set: { if !$0 { model.untrashable = [] } }
        )) {
            Button("Delete Permanently", role: .destructive) { model.deleteUntrashablePermanently() }
            Button("Cancel", role: .cancel) { model.untrashable = [] }
        } message: {
            Text("\(model.untrashable.count) file(s) are on a volume that doesn't support the Trash. Delete them permanently instead?")
        }
        .alert("Error", isPresented: Binding(
            get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } }
        )) {
            Button("OK") { model.errorMessage = nil }
        } message: { Text(model.errorMessage ?? "") }
        .alert("Rawmance", isPresented: Binding(
            get: { infoBanner != nil }, set: { if !$0 { infoBanner = nil } }
        )) {
            Button("OK") { infoBanner = nil }
        } message: { Text(infoBanner ?? "") }
        .onChange(of: model.folder) { _, _ in selection = [] }
    }

    private var controlBar: some View {
        @Bindable var model = model
        return HStack(spacing: 16) {
            Image(systemName: "folder")
            Text(model.folder?.path ?? "No folder selected")
                .lineLimit(1).truncationMode(.middle)
                .foregroundStyle(model.folder == nil ? .secondary : .primary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(model.folder?.path ?? "")

            Text("Blur threshold")
            // Logarithmic slider: most of the interesting range is at the low end.
            Slider(value: Binding(get: { log(model.threshold) },
                                  set: { model.threshold = exp($0).rounded() }),
                   in: log(2.0)...log(500.0))
                .frame(width: 200)
                .help("Photos with a sharpness score below this value count as blurry. Raise it to catch more, lower it if sharp photos are flagged.")
            Text("\(Int(model.threshold))")
                .monospacedDigit().frame(width: 36, alignment: .trailing)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        @Bindable var model = model
        ToolbarItem(placement: .principal) {
            Picker("View", selection: $model.mode) {
                ForEach(AppModel.Mode.allCases) { m in Label(m.title, systemImage: m.icon).tag(m) }
            }
            .pickerStyle(.segmented)
            .labelStyle(.titleAndIcon)
            .help("Review & Rank: every photo rated 1–10 and sorted into Top Picks / Good / Not Good / Blurry · Auto Edit: edit photos into JPGs · Search: find photos by the text in them, e.g. a race bib number · Align: keep one object (e.g. the ball) on the same spot in every photo, for slides and a slideshow video")
        }
        ToolbarItemGroup {
            Menu {
                Button("Choose Folder…") { model.chooseFolder() }
                if !model.settings.recentFolders.isEmpty {
                    Divider()
                    Section("Recent Folders") {
                        ForEach(model.settings.recentFolders, id: \.self) { path in
                            Button(URL(fileURLWithPath: path).lastPathComponent + " — " + path) {
                                let url = URL(fileURLWithPath: path)
                                if FileManager.default.fileExists(atPath: path) {
                                    model.folder = url
                                    model.startScan()
                                }
                            }
                        }
                    }
                }
            } label: {
                Label("Choose Folder", systemImage: "folder.badge.plus")
            } primaryAction: {
                model.chooseFolder()
            }
            .help("Choose a folder to scan (or pick a recent folder from the arrow)")

            if model.isScanning {
                Button { model.stopScan() } label: { Label("Stop", systemImage: "stop.fill") }
                    .help("Stop scanning")
            } else {
                Menu {
                    Button("Rescan Everything (ignore cache)") { model.startScan(ignoreCache: true) }
                } label: {
                    Label("Scan", systemImage: "arrow.clockwise")
                } primaryAction: {
                    model.startScan()
                }
                .disabled(model.folder == nil)
                .help("Scan, rate and sort the folder (already-analysed photos come from the cache). Use the arrow to redo everything.")
            }

            Menu {
                Toggle("Also scan JPEG / HEIC / TIFF / PNG", isOn: $model.includeNonRaw)
                Toggle("Delete permanently (skip Trash)", isOn: $model.deletePermanently)
                Divider()
                Button("Export Shoot Report (CSV)…") { exportShootReport(.csv) }
                    .disabled(model.results.isEmpty)
                Button("Export Shoot Report (JSON)…") { exportShootReport(.json) }
                    .disabled(model.results.isEmpty)
                Button("Import Lightroom XMP Sidecars") {
                    let n = model.importXMPSidecars()
                    infoBanner = n > 0 ? "Imported ratings, flags or edits from \(n) XMP sidecar(s)." : "No XMP sidecar files found next to these photos."
                }
                .disabled(model.results.isEmpty)
                Button("Sync Status & Labels to Finder Tags") {
                    model.applyFinderTags()
                    infoBanner = "Applied Finder colour tags to \(model.results.count) photos."
                }
                .disabled(model.results.isEmpty)
                Divider()
                Button("Undo all “Keep” marks (\(model.kept.count))") { model.resetKept() }
                    .disabled(model.kept.isEmpty)
                Divider()
                Button("Clear Cache for This Folder & Rescan") { model.clearCacheForFolderAndRescan() }
                    .disabled(model.folder == nil || model.isScanning)
                Divider()
                SettingsLink { Text("All Settings…") }
            } label: { Label("Options", systemImage: "slider.horizontal.3") }
                .help("Options")
        }
    }

    private func exportShootReport(_ fmt: ReportFormat) {
        let p = NSSavePanel()
        p.allowedContentTypes = [fmt == .csv ? .commaSeparatedText : .json]
        p.nameFieldStringValue = "\(model.folder?.lastPathComponent ?? "Shoot") Report.\(fmt.rawValue)"
        guard p.runModal() == .OK, let out = p.url else { return }
        do {
            try model.exportReport(to: out, format: fmt)
            NSWorkspace.shared.activateFileViewerSelecting([out])
        } catch {
            model.errorMessage = "Couldn't write report: \(error.localizedDescription)"
        }
    }
}

// MARK: - Review

struct ReviewView: View {
    @Environment(AppModel.self) private var model
    @Environment(EditModel.self) private var editor
    @Binding var selection: Set<URL>
    @Binding var previewURL: URL?
    @Binding var comparePair: ComparePair?
    @Binding var pendingDelete: [ScannedImage]
    /// The photo the keyboard acts on (highlighted). Arrows move it.
    @State private var current: URL?
    @FocusState private var gridFocused: Bool
    @FocusState private var searchFocused: Bool
    @State private var gridWidth: CGFloat = 900
    @State private var page = 0

    var body: some View {
        let shown = model.filtered
        VStack(spacing: 0) {
            filterBar
            Divider()
            actionBar(shown)
            Divider()
            content(shown)
            if Pagination.showsBar(total: shown.count) {
                Divider()
                PaginationBar(page: $page, total: shown.count)
            }
            Divider()
            statusBar(shown)
        }
        .onChange(of: model.statusFilter) { _, f in
            page = 0
            if f == .top { editor.loadCachedCritiques(shown.map(\.url)) }
        }
        .onChange(of: model.categoryFilter) { _, _ in page = 0 }
        .onChange(of: model.colorFilter) { _, _ in page = 0 }
        .onChange(of: model.burstFilter) { _, _ in page = 0 }
        .onChange(of: model.peopleFilter) { _, _ in page = 0 }
        .onChange(of: model.searchText) { _, _ in page = 0 }
        .onChange(of: model.sortOrder) { _, _ in page = 0 }
        .onChange(of: model.minRating) { _, _ in page = 0 }
        .onChange(of: model.maxRating) { _, _ in page = 0 }
        .onChange(of: model.folder) { _, _ in page = 0 }
    }

    private var filterBar: some View {
        @Bindable var model = model
        let counts = model.statusCounts
        return VStack(alignment: .leading, spacing: 8) {
            Picker("Show", selection: $model.statusFilter) {
                ForEach(StatusFilter.allCases) { f in
                    Text(label(f, counts)).tag(f)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .help("Show one group: Top Picks, Good, Not Good, Blurry — or Not Good + Blurry together to clean up")

            HStack(spacing: 12) {
                HStack(spacing: 4) {
                    Text("Rating")
                    Picker("", selection: $model.minRating) {
                        ForEach(1...10, id: \.self) { Text("\($0)").tag($0) }
                    }
                    .frame(width: 56).labelsHidden()
                    Text("to")
                    Picker("", selection: $model.maxRating) {
                        ForEach(1...10, id: \.self) { Text("\($0)").tag($0) }
                    }
                    .frame(width: 56).labelsHidden()
                }
                .onChange(of: model.minRating) { _, v in if model.maxRating < v { model.maxRating = v } }
                .onChange(of: model.maxRating) { _, v in if model.minRating > v { model.minRating = v } }

                Picker("Scene", selection: $model.categoryFilter) {
                    Text("All scenes").tag(SceneCategory?.none)
                    Divider()
                    ForEach(model.categoriesFound, id: \.self) { c in Text(c.title).tag(SceneCategory?.some(c)) }
                }
                .frame(width: 170)

                Picker("People", selection: $model.peopleFilter) {
                    Text("All photos").tag(PeopleFilter?.none)
                    Divider()
                    ForEach(PeopleFilter.allCases) { Text($0.title).tag(PeopleFilter?.some($0)) }
                }
                .frame(width: 215)
                .help("Faces found on your Mac: eyes open or closed, smiling, or not ready (looking away, mid-word, blurred)")

                Picker("Label", selection: $model.colorFilter) {
                    Text("All labels").tag(ColorLabel?.none)
                    Divider()
                    ForEach(ColorLabel.allCases) { cl in
                        Text(cl.title).tag(ColorLabel?.some(cl))
                    }
                }
                .frame(width: 135)

                Picker("Sort", selection: $model.sortOrder) {
                    ForEach(SortOrder.allCases) { Text($0.title).tag($0) }
                }
                .frame(width: 170)

                HStack(spacing: 4) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search filename, scene, camera…", text: $model.searchText)
                        .textFieldStyle(.plain)
                        .focused($searchFocused)
                        .onSubmit { gridFocused = true }
                    if !model.searchText.isEmpty {
                        Button { model.searchText = "" } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .textBackgroundColor)))
                .frame(minWidth: 160, maxWidth: 260)
                .background {
                    Button("") { searchFocused = true }
                        .keyboardShortcut("f", modifiers: .command)
                        .hidden()
                }

                Spacer()
                if model.burstFilter != nil {
                    Button("Exit Burst View") { model.burstFilter = nil }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                }
                if model.statusFilter != .all || model.minRating != 1 || model.maxRating != 10
                    || model.categoryFilter != nil || model.colorFilter != nil
                    || model.burstFilter != nil || !model.searchText.isEmpty {
                    Button("Reset Filters") {
                        model.statusFilter = .all; model.minRating = 1; model.maxRating = 10
                        model.categoryFilter = nil; model.colorFilter = nil
                        model.burstFilter = nil; model.searchText = ""
                    }
                }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
    }

    private func label(_ f: StatusFilter, _ c: [PhotoStatus: Int]) -> String {
        let n: Int = switch f {
        case .all: c.values.reduce(0, +)
        case .top: c[.top] ?? 0
        case .good: c[.good] ?? 0
        case .notGood: c[.notGood] ?? 0
        case .blurry: c[.blurry] ?? 0
        case .rejects: (c[.notGood] ?? 0) + (c[.blurry] ?? 0)
        }
        return "\(f.title) (\(n))"
    }

    private func actionBar(_ shown: [ScannedImage]) -> some View {
        let selected = shown.filter { selection.contains($0.url) }
        let rejectsView = [.notGood, .blurry, .rejects].contains(model.statusFilter)
        let burstExtras = model.nonBestBurstFrames(in: shown)
        return HStack(spacing: 10) {
            Button("Select All \(shown.count)") { selection.formUnion(shown.map(\.url)) }.disabled(shown.isEmpty)
            Button("Select None") { selection = [] }.disabled(selection.isEmpty)
            Text(selected.isEmpty
                 ? "←→↑↓ move · D/X delete · K/P keep · U unflag · 1–9/0 rate · C compare · ↩ preview"
                 : "\(selected.count) selected · D deletes / K keeps / 1–9 rates the selection")
                .foregroundStyle(.secondary).font(.callout).lineLimit(1)
            Spacer()
            if selected.count == 2 || (selected.isEmpty && shown.count >= 2) {
                Button {
                    openCompare(shown)
                } label: {
                    Label("Compare", systemImage: "rectangle.split.2x1")
                }
                .help("Compare two photos side-by-side (C)")
            }
            if !burstExtras.isEmpty && selected.isEmpty {
                Button {
                    pendingDelete = burstExtras
                } label: {
                    Label("Clean Up \(burstExtras.count) Burst Duplicates", systemImage: "square.stack.3d.up.slash")
                }
                .help("Delete non-best frames of multi-shot bursts in this view (keeps the best shot of each burst)")
            }
            if model.statusFilter == .top, editor.settings.aiEnabled {
                if editor.isJudging {
                    ProgressView(value: Double(editor.judgeDone), total: Double(max(editor.judgeTotal, 1))).frame(width: 100)
                    Text("AI judging \(editor.judgeDone)/\(editor.judgeTotal)").font(.callout)
                    Button("Stop") { editor.cancel() }
                } else {
                    Button {
                        editor.judge(Array((selected.isEmpty ? shown : selected).prefix(editor.settings.topPicksCount)).map(\.url))
                    } label: {
                        Label("AI Judge \(min(selected.isEmpty ? shown.count : selected.count, editor.settings.topPicksCount))",
                              systemImage: "sparkles")
                    }
                    .disabled(shown.isEmpty)
                    .help("Ask \(editor.aiDescription) to judge these like a competition judge (one call per photo, max \(editor.settings.topPicksCount); cached)")
                }
            }
            if !selected.isEmpty {
                Button {
                    model.keep(selected)
                    selection.subtract(selected.map(\.url))
                } label: { Label("Keep", systemImage: "checkmark") }
                    .help("Not blurry / not bad: move to Good")
                Button {
                    let urls = selected.map(\.url)
                    model.addToEdit(urls)
                    editor.autoEdit(urls, root: model.folder, overrides: editor.overrides(for: urls))
                    model.editFocus = urls.first
                    model.mode = .edit
                } label: { Label("Auto Edit", systemImage: "wand.and.stars") }
                    .disabled(editor.isRunning)
                Button(role: .destructive) { pendingDelete = selected } label: {
                    Label("Delete \(selected.count)", systemImage: "trash")
                }
                .tint(.red)
            } else if rejectsView && !shown.isEmpty {
                Button(role: .destructive) { pendingDelete = shown } label: {
                    Label("Delete All \(shown.count)", systemImage: "trash")
                }
                .tint(.red)
                .help("Delete every photo in this list")
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 7)
    }

    @ViewBuilder
    private func content(_ shown: [ScannedImage]) -> some View {
        if model.folder == nil {
            ContentUnavailableView {
                VStack(spacing: 12) {
                    AppLogo(size: 96)
                    Text("Choose a folder")
                }
            } description: {
                Text("Pick a folder (or an external drive). Every photo is scanned once, rated 1–10 and sorted into Top Picks, Good, Not Good and Blurry.")
            } actions: {
                Button("Choose Folder…") { model.chooseFolder() }.buttonStyle(.borderedProminent)
            }
        } else if model.results.isEmpty {
            if model.isScanning {
                ContentUnavailableView("Scanning…", systemImage: "magnifyingglass",
                                       description: Text("Photos appear here as they are rated."))
            } else {
                ContentUnavailableView {
                    Label("Not scanned yet", systemImage: "photo.on.rectangle")
                } description: {
                    Text(model.totalFiles == 0 && model.processed == 0
                         ? "Press Scan to rate and sort the photos in this folder."
                         : "No photos were found in this folder.")
                } actions: {
                    Button("Scan") { model.startScan() }.buttonStyle(.borderedProminent)
                }
            }
        } else if shown.isEmpty {
            ContentUnavailableView("Nothing matches these filters", systemImage: "line.3.horizontal.decrease.circle",
                                   description: Text("Change the group, rating range or scene type above."))
        } else {
            let pageItems = Pagination.slice(shown, page: page, size: SettingsStore.shared.pageSize)
            let selectedInOrder = selection.isEmpty ? [] : shown.map(\.url).filter(selection.contains)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 220, maximum: 300), spacing: 14)], spacing: 14) {
                        ForEach(pageItems) { item in
                            ReviewCard(item: item, selected: selection.contains(item.url),
                                       isCurrent: current == item.url,
                                       editTargets: selection.contains(item.url) && selection.count > 1 ? selectedInOrder : [item.url],
                                       onToggle: { current = item.url; gridFocused = true; toggle(item.url) },
                                       onOpen: { current = item.url; previewURL = item.url },
                                       onDelete: { current = item.url; deleteCurrent(shown) })
                                .id(item.url)
                        }
                    }
                    .padding(14)
                    .background(GeometryReader { g in Color.clear.onAppear { gridWidth = g.size.width }
                        .onChange(of: g.size.width) { _, w in gridWidth = w } })
                }
                .focusable()
                .focused($gridFocused)
                .focusEffectDisabled()
                .onAppear { gridFocused = true }
                .onChange(of: page) { _, _ in
                    if let first = Pagination.slice(shown, page: page, size: SettingsStore.shared.pageSize).first {
                        proxy.scrollTo(first.url, anchor: .top)
                    }
                }
                .onKeyPress(.leftArrow) { move(-1, shown, proxy) }
                .onKeyPress(.rightArrow) { move(1, shown, proxy) }
                .onKeyPress(.upArrow) { move(-columns, shown, proxy) }
                .onKeyPress(.downArrow) { move(columns, shown, proxy) }
                .onKeyPress(characters: CharacterSet(charactersIn: "dD")) { _ in deleteCurrent(shown); return .handled }
                .onKeyPress(.delete) { deleteCurrent(shown); return .handled }
                .onKeyPress(characters: CharacterSet(charactersIn: "kKpP")) { _ in
                    let t = targets(shown)
                    model.setFlag(.pick, for: t)
                    keepCurrent(shown)
                    return .handled
                }
                .onKeyPress(characters: CharacterSet(charactersIn: "xX")) { _ in
                    let t = targets(shown)
                    model.setFlag(.reject, for: t)
                    selection.subtract(t.map(\.url))
                    advance(from: shown, removing: t)
                    return .handled
                }
                .onKeyPress(characters: CharacterSet(charactersIn: "uU")) { _ in
                    model.setFlag(nil, for: targets(shown))
                    return .handled
                }
                .onKeyPress(characters: CharacterSet(charactersIn: "cC")) { _ in
                    openCompare(shown)
                    return .handled
                }
                .onKeyPress(characters: CharacterSet(charactersIn: "eE")) { _ in
                    let urls = targets(shown).map(\.url)
                    guard !urls.isEmpty, !editor.isRunning else { return .ignored }
                    model.addToEdit(urls)
                    editor.autoEdit(urls, root: model.folder, overrides: editor.overrides(for: urls))
                    model.editFocus = urls.first
                    model.mode = .edit
                    return .handled
                }
                .onKeyPress(characters: CharacterSet(charactersIn: "0123456789-")) { press in
                    let t = targets(shown)
                    guard !t.isEmpty else { return .ignored }
                    if press.characters == "-" {
                        model.setManualRating(nil, for: t)
                    } else if press.characters == "0" {
                        model.setManualRating(10, for: t)
                    } else if let n = Int(press.characters), (1...9).contains(n) {
                        model.setManualRating(n, for: t)
                    }
                    return .handled
                }
                .onKeyPress(.space) {
                    if let c = currentItem(shown) { toggle(c.url) }
                    return .handled
                }
                .onKeyPress(.return) {
                    if let c = currentItem(shown) { previewURL = c.url }
                    return .handled
                }
            }
        }
    }

    /// Cards per row (matches the adaptive grid: min 220 wide, 14 spacing, 14 padding).
    private var columns: Int { max(1, Int((gridWidth - 28 + 14) / (220 + 14))) }

    private func currentItem(_ shown: [ScannedImage]) -> ScannedImage? {
        if let current, let i = shown.first(where: { $0.url == current }) { return i }
        return Pagination.slice(shown, page: page, size: SettingsStore.shared.pageSize).first
    }

    private func move(_ delta: Int, _ shown: [ScannedImage], _ proxy: ScrollViewProxy) -> KeyPress.Result {
        guard !shown.isEmpty else { return .ignored }
        let idx = current.flatMap { c in shown.firstIndex { $0.url == c } }
        let size = SettingsStore.shared.pageSize
        let next = idx.map { min(max($0 + delta, 0), shown.count - 1) }
            ?? Pagination.clamped(page, total: shown.count, size: size) * size
        current = shown[next].url
        // Arrow keys continue onto the next / previous page.
        let target = Pagination.page(containing: next, size: size)
        if target != Pagination.clamped(page, total: shown.count, size: size) { page = target }
        withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(shown[next].url) }
        return .handled
    }

    /// Acts on the selection if there is one, otherwise on the highlighted photo.
    private func targets(_ shown: [ScannedImage]) -> [ScannedImage] {
        let sel = shown.filter { selection.contains($0.url) }
        if !sel.isEmpty { return sel }
        return currentItem(shown).map { [$0] } ?? []
    }

    /// After photos leave the list, highlight the one that took the first one's place.
    private func advance(from shown: [ScannedImage], removing gone: [ScannedImage]) {
        guard let first = gone.first, let idx = shown.firstIndex(of: first) else { return }
        let after = model.filtered
        if let c = current, after.contains(where: { $0.url == c }) { return }
        current = after.isEmpty ? nil : after[min(idx, after.count - 1)].url
        if let current, let i = after.firstIndex(where: { $0.url == current }) {
            page = Pagination.page(containing: i, size: SettingsStore.shared.pageSize)
        }
    }

    private func deleteCurrent(_ shown: [ScannedImage]) {
        let t = targets(shown)
        guard !t.isEmpty else { return }
        model.delete(t)
        selection.subtract(t.map(\.url))
        advance(from: shown, removing: t)
    }

    private func keepCurrent(_ shown: [ScannedImage]) {
        let t = targets(shown)
        guard !t.isEmpty else { return }
        model.keep(t)
        selection.subtract(t.map(\.url))
        advance(from: shown, removing: t)
    }

    private func toggle(_ url: URL) {
        if selection.contains(url) { selection.remove(url) } else { selection.insert(url) }
    }

    private func openCompare(_ shown: [ScannedImage]) {
        let sel = shown.filter { selection.contains($0.url) }
        if sel.count >= 2 {
            comparePair = ComparePair(left: sel[0], right: sel[1])
            return
        }
        guard let cur = currentItem(shown) else { return }
        if let bid = cur.burstID,
           let other = model.results.first(where: { $0.burstID == bid && $0.url != cur.url && $0.bestOfBurst })
            ?? model.results.first(where: { $0.burstID == bid && $0.url != cur.url }) {
            comparePair = ComparePair(left: cur, right: other)
            return
        }
        if let idx = shown.firstIndex(of: cur) {
            let otherIdx = idx + 1 < shown.count ? idx + 1 : max(0, idx - 1)
            if otherIdx != idx {
                comparePair = ComparePair(left: cur, right: shown[otherIdx])
            }
        }
    }

    private func statusBar(_ shown: [ScannedImage]) -> some View {
        let c = model.statusCounts
        return HStack(spacing: 10) {
            if model.isListingFiles {
                ProgressView().controlSize(.small)
                Text("Looking for files… \(model.filesListed) found")
            } else if model.isGrouping {
                ProgressView().controlSize(.small)
                Text("Finding bursts of similar shots…")
            } else if model.isScanning {
                ProgressView(value: Double(model.processed), total: Double(max(model.totalFiles, 1))).frame(width: 180)
                Text("Rated \(model.processed) of \(model.totalFiles)")
                if model.fromCache > 0 { Text("· \(model.fromCache) from cache").foregroundStyle(.secondary) }
                if model.pendingCount > 0 {
                    Text("· Blurry filter already works; ratings still coming").foregroundStyle(.secondary)
                }
            } else if model.totalFiles > 0 {
                Text("\(model.results.count) photos rated")
                if model.toAnalyze > 0 { Text("(\(model.toAnalyze) newly analysed)").foregroundStyle(.secondary) }
            }
            Spacer()
            if model.unreadable > 0 { Text("\(model.unreadable) unreadable").foregroundStyle(.orange) }
            Label("\(c[.top] ?? 0)", systemImage: "star.fill").foregroundStyle(.yellow)
            Label("\(c[.good] ?? 0)", systemImage: "checkmark.circle").foregroundStyle(.green)
            Label("\(c[.notGood] ?? 0)", systemImage: "hand.thumbsdown").foregroundStyle(.orange)
            Label("\(c[.blurry] ?? 0)", systemImage: "camera.metering.unknown").foregroundStyle(.red)
            if let p = c[.pending], p > 0 { Label("\(p)", systemImage: "hourglass").foregroundStyle(.secondary) }
            Text("· showing \(shown.count)").bold()
        }
        .font(.callout).monospacedDigit()
        .padding(.horizontal, 14).padding(.vertical, 7)
    }
}

struct ReviewCard: View {
    let item: ScannedImage
    let selected: Bool
    var isCurrent = false
    /// What "Auto Edit" in the context menu applies to: the whole selection if this card is in it.
    var editTargets: [URL] = []
    let onToggle: () -> Void
    let onOpen: () -> Void
    let onDelete: () -> Void
    @Environment(AppModel.self) private var model
    @Environment(EditModel.self) private var editor
    @State private var hovering = false

    var body: some View {
        let status = model.status(item)
        let rating = model.rating(item)
        let critique = editor.critiques[item.url]
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .topLeading) {
                ThumbnailView(url: item.url, maxPixel: 480)
                    .frame(maxWidth: .infinity).frame(height: 170)
                    .background(.black.opacity(0.85))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                HStack {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.title2).symbolRenderingMode(.palette)
                        .foregroundStyle(.white, selected ? Color.accentColor : .black.opacity(0.35))
                    if let flag = model.flags[item.url] {
                        Image(systemName: flag == .pick ? "flag.fill" : "xmark.octagon.fill")
                            .font(.caption.bold())
                            .padding(4)
                            .background(Circle().fill(.black.opacity(0.6)))
                            .foregroundStyle(flag == .pick ? .green : .red)
                    }
                    if let cl = model.colorLabels[item.url] {
                        Circle().fill(colorForLabel(cl)).frame(width: 10, height: 10)
                            .overlay(Circle().stroke(.white.opacity(0.8), lineWidth: 1))
                    }
                    Spacer()
                    if item.burstSize > 1, let bid = item.burstID {
                        Button {
                            model.burstFilter = (model.burstFilter == bid) ? nil : bid
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "square.stack.3d.forward.dottedline")
                                Text("\(item.burstSize)")
                            }
                            .font(.caption2.bold())
                            .padding(.horizontal, 6).padding(.vertical, 3)
                            .background(Capsule().fill(.black.opacity(0.65)))
                            .foregroundStyle(item.bestOfBurst ? .yellow : .white)
                        }
                        .buttonStyle(.plain)
                        .help("Burst of \(item.burstSize) shots — click to inspect this burst")
                    }
                    RatingBadge(rating: rating, isManual: model.manualRatings[item.url] != nil)
                }
                .padding(6)
            }
            .contentShape(Rectangle())
            .onTapGesture(count: 2, perform: onOpen)
            .onTapGesture(perform: onToggle)

            HStack(spacing: 6) {
                StatusChip(status: status)
                Text(item.category.title).font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 4)
                Text(item.name).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            if let critique, !critique.reason.isEmpty {
                Label { Text(critique.reason).font(.caption).lineLimit(3) } icon: {
                    Image(systemName: "sparkles").foregroundStyle(.purple)
                }
                .help("\(critique.verdict.title) · \(critique.category) — judged by \(critique.source)")
            }
            Text(model.reason(item)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 6) {
                if status == .blurry || status == .notGood {
                    Button { withAnimation { model.keep([item]) } } label: { Label("Keep", systemImage: "checkmark") }
                        .help("It's fine – move it to Good (K)")
                }
                Spacer()
                Button(role: .destructive, action: onDelete) { Label("Delete", systemImage: "trash") }
                    .tint(.red)
                    .help("Delete (D) — you get 5 seconds to undo")
            }
            .controlSize(.small)
            .buttonStyle(.bordered)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(
            selected ? Color.accentColor : status == .top ? Color.yellow.opacity(0.7) : hovering ? Color.secondary.opacity(0.4) : .clear,
            lineWidth: 2))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(isCurrent ? Color.primary.opacity(0.85) : .clear,
                                                                  style: StrokeStyle(lineWidth: 2, dash: [6, 3]))
            .padding(-4))
        .onHover { hovering = $0 }
        .contextMenu {
            let targets = editTargets.isEmpty ? [item.url] : editTargets
            let targetItems = model.results.filter { targets.contains($0.url) }
            Button("Open Preview") { onOpen() }
            Button("Reveal in Finder") { model.revealInFinder(item) }
            if status == .blurry || status == .notGood { Button("Keep (it's fine)") { model.keep(targetItems.isEmpty ? [item] : targetItems) } }
            if item.burstSize > 1, let bid = item.burstID {
                Button(model.burstFilter == bid ? "Exit Burst Filter" : "Show All \(item.burstSize) Photos in This Burst") {
                    model.burstFilter = (model.burstFilter == bid) ? nil : bid
                }
            }
            Divider()
            Menu("Triage Flag") {
                Button("Pick (P)") { model.setFlag(.pick, for: targetItems.isEmpty ? [item] : targetItems) }
                Button("Reject (X)") { model.setFlag(.reject, for: targetItems.isEmpty ? [item] : targetItems) }
                Button("Unflag (U)") { model.setFlag(nil, for: targetItems.isEmpty ? [item] : targetItems) }
            }
            Menu("Set Rating (1–10)") {
                ForEach(1...10, id: \.self) { r in
                    Button("★ \(r) / 10") { model.setManualRating(r, for: targetItems.isEmpty ? [item] : targetItems) }
                }
                Divider()
                Button("Automatic Rating") { model.setManualRating(nil, for: targetItems.isEmpty ? [item] : targetItems) }
            }
            Menu("Colour Label") {
                ForEach(ColorLabel.allCases) { cl in
                    Button(cl.title) { model.setColorLabel(cl, for: targetItems.isEmpty ? [item] : targetItems) }
                }
                Divider()
                Button("None") { model.setColorLabel(nil, for: targetItems.isEmpty ? [item] : targetItems) }
            }
            Divider()
            Button(targets.count > 1 ? "Auto Edit \(targets.count) Photos" : "Auto Edit") {
                model.addToEdit(targets)
                editor.autoEdit(targets, root: model.folder, overrides: editor.overrides(for: targets), force: true)
                model.editFocus = item.url
                model.mode = .edit
            }
            .disabled(editor.isRunning)
            Button("Align on This Object…") {
                model.alignRequest = AppModel.AlignRequest(url: item.url, scope: targets.count > 1 ? targets : nil)
                model.mode = .align
            }
            .help("Box an object (e.g. the ball) in this photo, then crop every photo so it stays on the same spot")
            Divider()
            Button("Delete", role: .destructive) { onDelete() }
        }
    }
}

struct RatingBadge: View {
    let rating: Int
    var isManual: Bool = false
    var body: some View {
        let color: Color = rating == 0 ? .gray : rating >= 9 ? .yellow : rating >= 7 ? .green : rating >= 4 ? .blue : rating >= 3 ? .orange : .red
        HStack(spacing: 2) {
            Image(systemName: isManual ? "hand.point.up.left.fill" : "star.fill").font(.caption2)
            Text(rating == 0 ? "…" : "\(rating)").font(.callout.bold()).monospacedDigit()
            Text("/10").font(.caption2)
        }
        .padding(.horizontal, 7).padding(.vertical, 3)
        .background(Capsule().fill(.black.opacity(0.65)))
        .foregroundStyle(color)
        .help(isManual ? "Manual rating \(rating)/10" : "Rating 1–10 (on-device: aesthetics, sharpness, exposure, faces, composition)")
    }
}

/// 2-Up Side-by-Side Comparison Sheet with synchronised zoom & pan.
struct CompareSheet: View {
    @State var pair: ComparePair
    @Binding var comparePair: ComparePair?
    @Environment(AppModel.self) private var model
    @Environment(EditModel.self) private var editor
    @State private var zoom: CGFloat = 1.0
    @State private var pan: CGSize = .zero
    @State private var dragStart: CGSize = .zero

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 2) {
                pane(pair.left, label: "Left")
                pane(pair.right, label: "Right")
            }
            .background(.black)

            Divider()
            HStack(spacing: 12) {
                ForEach([1.0, 2.0, 4.0], id: \.self) { z in
                    Button("\(Int(z))×") {
                        withAnimation(.easeInOut(duration: 0.15)) {
                            zoom = z
                            if z == 1 { pan = .zero; dragStart = .zero }
                        }
                    }
                    .buttonStyle(.bordered)
                }
                Text("Double-click or drag to inspect focus side-by-side").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Keep Left & Delete Right") {
                    model.keep([pair.left])
                    model.delete([pair.right])
                    comparePair = nil
                }
                Button("Keep Right & Delete Left") {
                    model.keep([pair.right])
                    model.delete([pair.left])
                    comparePair = nil
                }
                Button("Close") { comparePair = nil }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(.borderedProminent)
            }
            .padding(12)
        }
        .frame(minWidth: 1050, idealWidth: 1350, minHeight: 660, idealHeight: 860)
    }

    private func pane(_ item: ScannedImage, label: String) -> some View {
        VStack(spacing: 0) {
            ZStack {
                ThumbnailView(url: item.url, maxPixel: 2000)
                    .scaleEffect(zoom)
                    .offset(pan)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 2)
                            .onChanged { v in
                                guard zoom > 1 else { return }
                                pan = CGSize(width: dragStart.width + v.translation.width,
                                             height: dragStart.height + v.translation.height)
                            }
                            .onEnded { _ in dragStart = pan }
                    )
                    .onTapGesture(count: 2) {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            if zoom > 1 { zoom = 1; pan = .zero; dragStart = .zero } else { zoom = 2.5 }
                        }
                    }
            }
            .clipped()
            .overlay(alignment: .topLeading) {
                HStack(spacing: 6) {
                    StatusChip(status: model.status(item))
                    RatingBadge(rating: model.rating(item), isManual: model.manualRatings[item.url] != nil)
                }
                .padding(8)
            }

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.name).font(.headline)
                    Text("Sharpness \(Int(item.score)) · \(model.reason(item))")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                Button("Keep") { model.keep([item]) }.controlSize(.small)
                Button("Delete", role: .destructive) {
                    model.delete([item])
                    comparePair = nil
                }.controlSize(.small).tint(.red)
            }
            .padding(10)
            .background(Color(nsColor: .controlBackgroundColor))
        }
    }
}

struct StatusChip: View {
    let status: PhotoStatus
    var body: some View {
        let color: Color = switch status {
        case .top: .yellow
        case .good: .green
        case .notGood: .orange
        case .blurry: .red
        case .pending: .gray
        }
        Label(status.title, systemImage: status.icon)
            .font(.caption.bold())
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(Capsule().fill(color.opacity(0.22)))
            .foregroundStyle(color)
    }
}

extension URL: @retroactive Identifiable {
    public var id: String { path }
}

/// "Deleted N photos · Undo" bar with a 5-second countdown; files are removed when it runs out.
struct UndoBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let last = model.pendingDeletes.last {
            TimelineView(.periodic(from: .now, by: 0.1)) { ctx in
                let left = max(0, last.deadline.timeIntervalSince(ctx.date))
                HStack(spacing: 12) {
                    Image(systemName: "trash").foregroundStyle(.red)
                    let n = model.pendingDeleteCount
                    Text(n == 1 ? "Deleted “\(model.pendingDeletes.last!.items[0].name)”" : "Deleted \(n) photos")
                        .lineLimit(1)
                    ProgressView(value: left, total: AppModel.undoSeconds).frame(width: 70)
                    Text("\(Int(left.rounded(.up)))s").monospacedDigit().foregroundStyle(.secondary)
                    Button("Undo") { model.undoDelete() }
                        .buttonStyle(.borderedProminent)
                        .help("Undo (⌘Z)")
                }
                .padding(.horizontal, 16).padding(.vertical, 10)
                .background(.regularMaterial, in: Capsule())
                .shadow(radius: 8, y: 2)
            }
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}
