import SwiftUI
import AppKit
import RawmanceCore

/// Paste choices shared by the grid and the editor.
let pasteChoices: [(title: String, groups: Set<EditGroup>)] = [
    ("All Except Crop & Rotate", EditGroup.creative),
    ("All Settings", Set(EditGroup.allCases)),
    ("Look Only", [.look]),
    ("Light & Colour", [.light, .color]),
    ("Detail & Effects", [.detail, .effects]),
    ("Crop & Rotate Only", [.geometry]),
]

/// Menu of all looks, grouped by family (with favourites at the top).
struct LookMenuItems: View {
    let action: (EditStyle) -> Void
    var body: some View {
        let favs = SettingsStore.shared.favoriteStyles
        if !favs.isEmpty {
            Section("★ Favourites") {
                ForEach(favs) { s in Button("★ " + s.title) { action(s) } }
            }
        }
        ForEach(EditStyle.Family.allCases) { fam in
            Section(fam.rawValue) {
                ForEach(fam.styles) { s in Button(s.title) { action(s) } }
            }
        }
    }
}

/// "Auto Edit" tab: only the photos sent here from Review (right-click → Auto Edit).
struct EditView: View {
    @Environment(AppModel.self) private var model
    @Environment(EditModel.self) private var editor
    @State private var selection: Set<URL> = []
    /// "auto", "style:<look>" or "preset:<id>".
    @AppStorage("autoEditLook") private var lookTag = "auto"
    @State private var compareURL: URL?
    @State private var page = 0
    @State private var current: URL?
    @FocusState private var gridFocused: Bool
    @State private var gridWidth: CGFloat = 900
    @State private var showSyncSheet = false
    @State private var syncGroups: Set<EditGroup> = EditGroup.creative

    var body: some View {
        let photos = model.editPhotos
        let pageItems = Pagination.slice(photos, page: page, size: editor.settings.pageSize)
        // Computed once per redraw, not once per card (that was O(cards × photos) and froze the UI).
        let selectedInOrder = selection.isEmpty ? [] : photos.map(\.url).filter(selection.contains)
        VStack(spacing: 0) {
            topBar(photos)
            Divider()
            if photos.isEmpty {
                ContentUnavailableView {
                    Label("No photos to edit yet", systemImage: "wand.and.stars")
                } description: {
                    Text("In Review, select photos, right-click and choose Auto Edit. They'll be edited and listed here.")
                }
            } else {
                ScrollViewReader { proxy in
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 200, maximum: 280), spacing: 12)], spacing: 12) {
                        ForEach(pageItems) { item in
                            EditCard(url: item.url, selected: selection.contains(item.url),
                                     isCurrent: current == item.url,
                                     targets: selection.contains(item.url) && selection.count > 1 ? selectedInOrder : [item.url],
                                     matchTargets: selectedInOrder.filter { $0 != item.url },
                                     onToggle: { current = item.url; gridFocused = true; toggle(item.url) },
                                     onOpen: { current = item.url; compareURL = item.url },
                                     onRemoved: { selection.subtract($0) })
                                .id(item.url)
                        }
                    }
                    .padding(12)
                    .background(GeometryReader { g in Color.clear.onAppear { gridWidth = g.size.width }
                        .onChange(of: g.size.width) { _, w in gridWidth = w } })
                }
                .focusable()
                .focused($gridFocused)
                .focusEffectDisabled()
                .onAppear { gridFocused = true; revealFocus(photos, proxy) }
                .onChange(of: page) { _, _ in
                    if let first = pageItems.first { proxy.scrollTo(first.url, anchor: .top) }
                }
                .onChange(of: model.editFocus) { _, _ in revealFocus(photos, proxy) }
                .onKeyPress(.leftArrow) { move(-1, photos, proxy) }
                .onKeyPress(.rightArrow) { move(1, photos, proxy) }
                .onKeyPress(.upArrow) { move(-columns, photos, proxy) }
                .onKeyPress(.downArrow) { move(columns, photos, proxy) }
                .onKeyPress(.space) {
                    if let c = currentItem(photos) { toggle(c.url) }
                    return .handled
                }
                .onKeyPress(.return) {
                    if let c = currentItem(photos) { compareURL = c.url }
                    return .handled
                }
                .onKeyPress(.delete) {
                    guard !editor.isRunning else { return .ignored }
                    let targets = selectedInOrder.isEmpty ? (currentItem(photos).map { [$0.url] } ?? []) : selectedInOrder
                    if !targets.isEmpty {
                        model.removeFromEdit(targets)
                        selection.subtract(targets)
                    }
                    return .handled
                }
                }
            }
            if Pagination.showsBar(total: photos.count) {
                Divider()
                PaginationBar(page: $page, total: photos.count)
            }
            Divider()
            statusBar(photos)
        }
        .sheet(item: $compareURL) { url in
            EditorSheet(url: url, list: photos.map(\.url), compareURL: $compareURL)
                .environment(model).environment(editor)
        }
        .sheet(isPresented: $showSyncSheet) {
            SyncSettingsSheet(groups: $syncGroups) { chosen in
                editor.paste(to: selectedInOrder, groups: chosen, root: model.folder)
            }
        }
        .onChange(of: model.folder) { _, _ in selection = []; page = 0 }
        .alert("Share", isPresented: Binding(get: { shareMessage != nil }, set: { if !$0 { shareMessage = nil } })) {
            Button("OK") { shareMessage = nil }
        } message: { Text(shareMessage ?? "") }
        .onChange(of: PresetStore.shared.presets) { _, _ in
            if lookTag.hasPrefix("preset:"), chosenPreset == nil { lookTag = "auto" }
        }
    }

    private var columns: Int { max(1, Int((gridWidth - 24 + 12) / (200 + 12))) }

    private func currentItem(_ photos: [ScannedImage]) -> ScannedImage? {
        if let current, let i = photos.first(where: { $0.url == current }) { return i }
        return Pagination.slice(photos, page: page, size: editor.settings.pageSize).first
    }

    private func move(_ delta: Int, _ photos: [ScannedImage], _ proxy: ScrollViewProxy) -> KeyPress.Result {
        guard !photos.isEmpty else { return .ignored }
        let idx = current.flatMap { c in photos.firstIndex { $0.url == c } }
        let size = editor.settings.pageSize
        let next = idx.map { min(max($0 + delta, 0), photos.count - 1) }
            ?? Pagination.clamped(page, total: photos.count, size: size) * size
        current = photos[next].url
        let target = Pagination.page(containing: next, size: size)
        if target != Pagination.clamped(page, total: photos.count, size: size) { page = target }
        withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(photos[next].url) }
        return .handled
    }

    /// Opens the page holding the photo sent here from the review grid and scrolls to it.
    private func revealFocus(_ photos: [ScannedImage], _ proxy: ScrollViewProxy) {
        guard let url = model.editFocus else { return }
        model.editFocus = nil
        guard let i = photos.firstIndex(where: { $0.url == url }) else { return }
        page = Pagination.page(containing: i, size: editor.settings.pageSize)
        DispatchQueue.main.async { proxy.scrollTo(url, anchor: .center) }
    }

    private func toggle(_ url: URL) {
        if selection.contains(url) { selection.remove(url) } else { selection.insert(url) }
    }

    private var chosenStyle: EditStyle? {
        lookTag.hasPrefix("style:") ? EditStyle(rawValue: String(lookTag.dropFirst(6))) : nil
    }

    /// The chosen preset (nil if "Automatic", a look, or a preset that was deleted).
    private var chosenPreset: UserPreset? {
        guard lookTag.hasPrefix("preset:") else { return nil }
        let id = String(lookTag.dropFirst(7))
        return PresetStore.shared.presets.first { $0.id.uuidString == id }
    }

    @State private var shareMessage: String?

    private func contactSheet(_ urls: [URL]) {
        let items = editor.sheetItems(urls)
        guard !items.isEmpty else { shareMessage = "Edit some photos first: the contact sheet shows edited photos."; return }
        let p = NSSavePanel()
        p.allowedContentTypes = [.pdf]
        p.nameFieldStringValue = "\(model.folder?.lastPathComponent ?? "Photos") Contact Sheet.pdf"
        guard p.runModal() == .OK, let out = p.url else { return }
        let title = model.folder?.lastPathComponent ?? "Photos"
        let opts = ContactSheet.PDFOptions(
            columns: editor.settings.pdfColumns,
            darkTheme: editor.settings.pdfDarkTheme,
            includeEXIF: editor.settings.pdfIncludeEXIF
        )
        Task.detached(priority: .userInitiated) {
            do {
                try ContactSheet.writePDF(items, title: title, columns: opts.columns, options: opts, to: out)
                await MainActor.run { _ = NSWorkspace.shared.open(out) }
            } catch {
                await MainActor.run { shareMessage = "Couldn't write the PDF: \(error.localizedDescription)" }
            }
        }
    }

    private func webGallery(_ urls: [URL]) {
        let items = editor.sheetItems(urls)
        guard let first = items.first else { shareMessage = "Edit some photos first: the gallery shows edited photos."; return }
        // index.html goes into the export folder, next to the edited files.
        let p = NSSavePanel()
        p.nameFieldStringValue = "index.html"
        p.allowedContentTypes = [.html]
        p.directoryURL = first.image.deletingLastPathComponent()
        p.message = "Save the gallery in (or above) the folder of edited photos so the links work."
        guard p.runModal() == .OK, let out = p.url else { return }
        do {
            _ = try ContactSheet.writeHTML(items, title: model.folder?.lastPathComponent ?? "Photos",
                                           in: out.deletingLastPathComponent(), outputFile: out)
            NSWorkspace.shared.open(out)
        } catch {
            shareMessage = "Couldn't write the gallery: \(error.localizedDescription)"
        }
    }

    private func topBar(_ photos: [ScannedImage]) -> some View {
        let targets = selection.isEmpty ? photos.map(\.url) : photos.map(\.url).filter(selection.contains)
        let selected = photos.map(\.url).filter(selection.contains)
        @Bindable var settings = editor.settings
        return HStack(spacing: 12) {
            Button("Select All") { selection = Set(photos.map(\.url)) }.disabled(photos.isEmpty)
            Button("Select None") { selection = [] }.disabled(selection.isEmpty)
            Button(selection.isEmpty ? "Clear List" : "Remove \(selected.count)") {
                model.removeFromEdit(selection.isEmpty ? photos.map(\.url) : selected)
                selection = []
            }
            .disabled(photos.isEmpty || editor.isRunning)
            .help("Take photos off this list (the edited files stay on disk)")
            Picker("Look", selection: $lookTag) {
                Text("Automatic").tag("auto")
                if !PresetStore.shared.presets.isEmpty {
                    Section("My Presets") {
                        ForEach(PresetStore.shared.presets) { Text($0.name).tag("preset:\($0.id.uuidString)") }
                    }
                }
                ForEach(EditStyle.Family.allCases) { fam in
                    Section(fam.rawValue) { ForEach(fam.styles) { Text($0.title).tag("style:\($0.rawValue)") } }
                }
            }
            .frame(width: 220)
            .help("Automatic picks the best look per scene. Choose a look or one of your presets to apply it to all.")
            Menu {
                Section("Paste copied settings") {
                    Button("Sync Settings… (Choose Groups)") { showSyncSheet = true }
                    Divider()
                    ForEach(pasteChoices, id: \.title) { c in
                        Button(c.title) { editor.paste(to: selected, groups: c.groups, root: model.folder) }
                    }
                }
                .disabled(editor.clipboard == nil)
                Section("Presets") {
                    if PresetStore.shared.presets.isEmpty {
                        Text("No presets yet: save one in the editor")
                    }
                    ForEach(PresetStore.shared.presets) { p in
                        Button(p.name) { editor.applyPreset(p, to: selected, root: model.folder) }
                    }
                }
            } label: {
                Label("Apply to \(selected.count)", systemImage: "square.on.square")
            }
            .fixedSize()
            .disabled(selected.isEmpty || editor.isRunning)
            .help("Paste copied settings or apply a preset to the selected photos")
            Menu {
                Button("Contact Sheet (PDF)…") { contactSheet(selected.isEmpty ? photos.map(\.url) : selected) }
                Button("Web Gallery (HTML)") { webGallery(selected.isEmpty ? photos.map(\.url) : selected) }
            } label: {
                Label("Share", systemImage: "square.grid.3x3")
            }
            .fixedSize()
            .help("Contact sheet or web gallery of the edited photos (selected, or all)")
            Picker("Export", selection: $settings.exportPreset) {
                ForEach(ExportPreset.allCases) { Text($0.title).tag($0) }
            }
            .frame(width: 250)
            .help("Format, size and colour space of exported files")
            Spacer()
            SettingsLink {
                Label(editor.aiDescription, systemImage: editor.settings.aiEnabled ? "sparkles" : "cpu")
                    .font(.callout)
            }
            .buttonStyle(.link)
            .help("Change in Settings → AI Editor")
            if editor.isRunning {
                Button("Stop") { editor.cancel() }
            } else {
                Button {
                    editor.autoEdit(targets, root: model.folder, style: chosenStyle, preset: chosenPreset)
                } label: {
                    Label(selection.isEmpty ? "Auto Edit All \(photos.count)" : "Auto Edit \(targets.count)",
                          systemImage: "wand.and.stars")
                }
                .buttonStyle(.borderedProminent)
                .disabled(targets.isEmpty)
                .keyboardShortcut("e")
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
        .background {
            // Keyboard shortcuts: ⇧⌘C copies the settings of the one selected photo, ⇧⌘V pastes them.
            if compareURL == nil {
                Group {
                    Button("") { if selected.count == 1 { editor.copySettings(from: selected[0]) } }
                        .keyboardShortcut("c", modifiers: [.command, .shift])
                    Button("") { editor.paste(to: selected, groups: EditGroup.creative, root: model.folder) }
                        .keyboardShortcut("v", modifiers: [.command, .shift])
                        .disabled(editor.clipboard == nil || selected.isEmpty || editor.isRunning)
                }
                .opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)
            }
        }
    }

    private func statusBar(_ photos: [ScannedImage]) -> some View {
        HStack(spacing: 10) {
            if editor.isRunning {
                ProgressView(value: Double(editor.done), total: Double(max(editor.total, 1))).frame(width: 160)
                Text(editor.phase)
                Text("\(editor.done) / \(editor.total)").monospacedDigit()
            } else if editor.total > 0 {
                Text(editor.groupCount > 0 ? "Last run: \(editor.total) photos in \(editor.groupCount) scenes"
                                           : "Last run: \(editor.total) photos")
            } else {
                Text("\(photos.count) photos · \(selection.count) selected")
            }
            if editor.clipboard != nil {
                Label("Settings copied", systemImage: "doc.on.clipboard").foregroundStyle(.secondary)
                    .help("Paste with ⇧⌘V or “Apply to” → Paste")
            }
            Spacer()
            if let err = editor.lastAIError {
                Label("AI error – used on-device edit", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange).help(err)
            }
            if editor.settings.aiEnabled {
                Text("AI calls: \(editor.aiCalls)" + (editor.aiReused > 0 ? " (+\(editor.aiReused) reused)" : ""))
                    .monospacedDigit().foregroundStyle(.secondary)
            }
        }
        .font(.callout)
        .padding(.horizontal, 14).padding(.vertical, 7)
    }
}

struct EditCard: View {
    let url: URL
    let selected: Bool
    var isCurrent = false
    /// Photos a context-menu action applies to (the selection, if this card is part of it).
    let targets: [URL]
    /// Selected photos other than this one (for "Match").
    var matchTargets: [URL] = []
    let onToggle: () -> Void
    let onOpen: () -> Void
    var onRemoved: ([URL]) -> Void = { _ in }
    @Environment(EditModel.self) private var editor
    @Environment(AppModel.self) private var model

    var body: some View {
        let edited = editor.editedURL(for: url)
        let status = editor.status[url]
        let analysis = editor.analysis(for: url)
        let recipe = editor.exportRecipe(for: url)
        let many = targets.count > 1 ? " (\(targets.count) Photos)" : ""
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .topLeading) {
                ThumbnailView(url: edited ?? url, maxPixel: 480)
                    .id("\(edited?.path ?? url.path)#\(editor.exportRevision)")
                    .frame(maxWidth: .infinity).frame(height: 160)
                    .background(.black.opacity(0.85))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.title2).symbolRenderingMode(.palette)
                    .foregroundStyle(.white, selected ? Color.accentColor : .black.opacity(0.35))
                    .padding(6)
                if let status, status != .done, status != .skipped, status != .keptManual {
                    StatusPill(status: status).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading).padding(6)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture(count: 2, perform: onOpen)
            .onTapGesture(perform: onToggle)

            HStack(spacing: 6) {
                Text(url.lastPathComponent).font(.callout).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 2)
                if edited != nil {
                    Label("Edited", systemImage: "wand.and.stars").labelStyle(.titleAndIcon)
                        .font(.caption2.bold()).foregroundStyle(.green)
                }
            }
            HStack(spacing: 4) {
                if let a = analysis {
                    Text(a.category.title).font(.caption2).padding(.horizontal, 5).padding(.vertical, 1)
                        .background(Capsule().fill(.quaternary))
                }
                if let r = recipe {
                    Text(Self.sourceLabel(r.source)).font(.caption2).foregroundStyle(.secondary)
                    Text(r.style.title).font(.caption2).foregroundStyle(.secondary)
                }
                Spacer()
                Button(action: onOpen) { Image(systemName: "slider.horizontal.3") }
                    .buttonStyle(.borderless).help("Edit / before & after")
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 2))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(isCurrent ? Color.primary.opacity(0.85) : .clear,
                                                                  style: StrokeStyle(lineWidth: 2, dash: [6, 3]))
            .padding(-4))
        .contextMenu {
            Button("Edit…") { onOpen() }
            Button("Auto Edit\(many)") { editor.autoEdit(targets, root: model.folder, force: true) }
            Menu("Apply Look\(many)") {
                LookMenuItems { s in editor.applyLook(s, to: targets, root: model.folder) }
            }
            Divider()
            Button("Copy Edit Settings") { editor.copySettings(from: url) }.disabled(recipe == nil)
            Button("Match Selected Photos to This Look") { editor.matchLook(of: url, to: matchTargets, root: model.folder) }
                .disabled(recipe == nil || matchTargets.isEmpty)
                .help("Gives the selected photos this photo's look and matches their colour balance to it")
            Menu("Paste Edit Settings\(many)") {
                ForEach(pasteChoices, id: \.title) { c in
                    Button(c.title) { editor.paste(to: targets, groups: c.groups, root: model.folder) }
                }
            }
            .disabled(editor.clipboard == nil)
            Menu("Apply Preset\(many)") {
                ForEach(PresetStore.shared.presets) { p in
                    Button(p.name) { editor.applyPreset(p, to: targets, root: model.folder) }
                }
            }
            .disabled(PresetStore.shared.presets.isEmpty)
            Divider()
            Button("Restore Previous Edit") { editor.restorePrevious(url, root: model.folder) }
                .disabled(editor.isRunning || editor.previousRecipe(for: url) == nil)
                .help("Brings back the edit that was saved before the current one (choose again to swap back)")
            Button("Discard Edits (Back to Original)\(many)") { editor.discardEdits(targets) }
                .disabled(editor.isRunning || !targets.contains { editor.exportRecipe(for: $0) != nil || editor.editedURL(for: $0) != nil })
                .help("Moves the exported files to the Trash and forgets the auto edit; originals are never changed")
            Button("Remove from Auto Edit\(many)") {
                model.removeFromEdit(targets)
                onRemoved(targets)
            }
            .disabled(editor.isRunning)
            Divider()
            Button("Reveal Original in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            if let edited {
                Button("Reveal Edited File in Finder") { NSWorkspace.shared.activateFileViewerSelecting([edited]) }
                Button("Open Edited File") { NSWorkspace.shared.open(edited) }
            }
        }
    }

    static func sourceLabel(_ source: String) -> String {
        switch source {
        case "Rules": "On-device"
        case "Manual": "Manual"
        case let s where s.hasPrefix("Preset"): "Preset"
        default: "AI"
        }
    }
}

struct StatusPill: View {
    let status: EditModel.Status
    var body: some View {
        let (text, color): (String, Color) = switch status {
        case .queued: ("Queued", .gray)
        case .analyzing: ("Analyzing", .blue)
        case .thinking: ("AI deciding", .purple)
        case .rendering: ("Rendering", .orange)
        case .done: ("Done", .green)
        case .skipped: ("Unchanged", .gray)
        case .keptManual: ("Kept your edit", .teal)
        case .failed(let e): ("Failed: \(e)", .red)
        }
        Text(text).font(.caption2.bold()).lineLimit(1)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(Capsule().fill(color.opacity(0.85)))
            .foregroundStyle(.white)
    }
}

// MARK: - Editor

/// Crop aspect ratios.
enum CropAspect: String, CaseIterable, Identifiable {
    case free, original, square, r4x5, r5x4, r3x2, r2x3, r16x9, r9x16
    var id: String { rawValue }
    var title: String {
        switch self {
        case .free: "Free"
        case .original: "Original"
        case .square: "1:1 Square"
        case .r4x5: "4:5 Portrait (Instagram)"
        case .r5x4: "5:4"
        case .r3x2: "3:2"
        case .r2x3: "2:3"
        case .r16x9: "16:9 Wide"
        case .r9x16: "9:16 Story"
        }
    }
    /// Width / height in pixels, or nil for free.
    func ratio(image: CGSize) -> Double? {
        switch self {
        case .free: nil
        case .original: image.height > 0 ? image.width / image.height : nil
        case .square: 1
        case .r4x5: 4.0 / 5
        case .r5x4: 5.0 / 4
        case .r3x2: 3.0 / 2
        case .r2x3: 2.0 / 3
        case .r16x9: 16.0 / 9
        case .r9x16: 9.0 / 16
        }
    }
    var swapped: CropAspect {
        switch self {
        case .r4x5: .r5x4
        case .r5x4: .r4x5
        case .r3x2: .r2x3
        case .r2x3: .r3x2
        case .r16x9: .r9x16
        case .r9x16: .r16x9
        default: self
        }
    }
}

/// Modal dialog allowing selective batch synchronization of chosen `EditGroup` categories.
struct SyncSettingsSheet: View {
    @Binding var groups: Set<EditGroup>
    let onApply: (Set<EditGroup>) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Sync Edit Settings").font(.headline)
            Text("Choose which groups of adjustments from the copied photo to apply to the selected photos:")
                .font(.caption).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 8) {
                ForEach(EditGroup.allCases) { g in
                    Toggle(g.title, isOn: Binding(
                        get: { groups.contains(g) },
                        set: { if $0 { groups.insert(g) } else { groups.remove(g) } }
                    ))
                }
            }
            .padding(.vertical, 4)
            HStack {
                Button("Select Creative") { groups = EditGroup.creative }
                Button("Select All") { groups = Set(EditGroup.allCases) }
                Button("Select None") { groups = [] }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                Button("Sync") {
                    onApply(groups)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(groups.isEmpty)
            }
        }
        .padding(18)
        .frame(width: 400)
    }
}

/// Full editor for one photo: live preview with before/after, an adjustment panel with every
/// setting, looks with strength, crop & rotate, presets and copy/paste.
struct EditorSheet: View {
    @State var url: URL
    let list: [URL]
    @Binding var compareURL: URL?
    @Environment(EditModel.self) private var editor
    @Environment(AppModel.self) private var model

    @State private var analysis: SceneAnalysis?
    /// The recipe being edited, and the one it started from (last export / automatic edit).
    @State private var working: EditRecipe?
    @State private var saved: EditRecipe?
    @State private var preview: CGImage?
    /// Whether `preview` was rendered without the crop (for the crop tool).
    @State private var previewUncropped = false
    @State private var split: CGFloat = 0.5
    @State private var sideBySide = false
    /// Zoom of the photo (1 = fit) and pan offset (points) while zoomed.
    @State private var zoom: CGFloat = 1
    @State private var zoomBase: CGFloat?
    @State private var pan: CGSize = .zero
    @State private var panStart: CGSize?
    @State private var cropping = false
    @State private var cropDraft = CGRect(x: 0, y: 0, width: 1, height: 1)
    @State private var aspect: CropAspect = .free
    @State private var pendingLeave: Int?? = nil // .some(nil) = close, .some(d) = step by d
    @State private var namingPreset = false
    @State private var presetName = ""
    @State private var presetError: String?
    // Undo / redo (slider drags are grouped: a pause of 0.6 s starts a new step).
    @State private var history: [EditRecipe] = []
    @State private var future: [EditRecipe] = []
    @State private var lastChange = Date.distantPast
    @State private var restoring = false
    @State private var histogram: HistogramData?
    @State private var showClipping = false
    /// Region tinted red in the preview ("Show mask"); never saved or exported.
    @State private var maskOverlay: MaskOverlay?
    @AppStorage("editorLookStrip") private var showLookStrip = true
    @State private var lookPreviews: [(EditStyle, CGImage)] = []
    @State private var curveChannel: CurveChannel = .rgb
    @State private var hslMode = 0
    @State private var collapsed: Set<String> = ["Tone Curve", "Colour Mixer", "Colour Grading", "Radial Filter", "Masks & Retouch"]
    @State private var aiInstruction = ""
    @State private var aiWorking = false
    @State private var lutNames: [String] = LUTLibrary.names()
    @State private var lookSearch = ""
    @State private var pickingWB = false
    @State private var showOriginalOnly = false
    @State private var showInfo = false
    @State private var snapshots: [(name: String, recipe: EditRecipe)] = []
    @State private var confirmDiscard = false
    @AppStorage("editorInspectorTab") private var inspectorTab: InspectorTab = .basic
    @AppStorage("advancedInspectorPage") private var advancedPage: AdvancedInspector.Page = .tools
    /// Selective-editing spot shown (and draggable) on the photo.
    @State private var selectedSpot: UUID?

    private var dirty: Bool { working != nil && working != saved }
    private var index: Int? { list.firstIndex(of: url) }
    private var renderKey: String {
        "\(url.path)|\(working?.fingerprint ?? "-")|\(cropping)|\(maskOverlay.map { "\($0)" } ?? "-")|\(previewPixels)"
    }
    /// Everything except the look, so the look strip only re-renders when something else changes.
    private var lookKey: String {
        guard var r = working else { return "-" }
        r.style = .natural; r.lookStrength = 1
        return "\(url.path)|\(r.fingerprint)|\(showLookStrip)"
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    imageArea.frame(maxWidth: .infinity, maxHeight: .infinity)
                        .simultaneousGesture(magnify, including: zoomGesturesActive ? .all : .subviews)
                        .simultaneousGesture(TapGesture(count: 2).onEnded {
                            if zoomGesturesActive { setZoom(isZoomed ? 1 : 2.5) }
                        }, including: zoomGesturesActive ? .all : .subviews)
                    if showLookStrip && !cropping { lookStrip }
                }
                .background(.black)
                Divider()
                inspector.frame(width: 300)
            }
            Divider()
            bottomBar.padding(12)
        }
        .frame(minWidth: 1050, idealWidth: 1350, minHeight: 680, idealHeight: 900)
        .task(id: url) { await load() }
        .task(id: renderKey) { await renderPreview() }
        .task(id: lookKey) { await renderLookPreviews() }
        .onChange(of: working) { old, new in
            guard old != nil, new != nil else { return }
            if restoring { restoring = false; return }
            if Date().timeIntervalSince(lastChange) > 0.6 {
                history.append(old!)
                if history.count > 100 { history.removeFirst() }
                future = []
            }
            lastChange = Date()
        }
        .onChange(of: editor.exportRevision) { _, _ in
            // Picks up exports made while the sheet is open (Save, Ask AI Again, …).
            if !dirty, let r = editor.exportRecipe(for: url), r != saved { working = r; saved = r }
        }
        .onChange(of: aspect) { _, a in
            guard let preview, let ratio = a.ratio(image: CGSize(width: preview.width, height: preview.height)) else { return }
            cropDraft = Self.maxRect(ratio: ratio, image: CGSize(width: preview.width, height: preview.height))
        }
        .confirmationDialog("Save changes to \(url.lastPathComponent)?",
                            isPresented: Binding(get: { pendingLeave != nil }, set: { if !$0 { pendingLeave = nil } })) {
            if !editor.isRunning {
                Button("Save") { save(); leave() }
            }
            Button("Discard Changes", role: .destructive) { working = saved; leave() }
            Button("Cancel", role: .cancel) { pendingLeave = nil }
        }
        .alert("Save Preset", isPresented: $namingPreset) {
            TextField("Name", text: $presetName)
            Button("Save") { if let working { PresetStore.shared.add(name: presetName, recipe: working) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Saves the look, light, colour, detail and effects (not the crop).")
        }
        .alert("Presets", isPresented: Binding(get: { presetError != nil }, set: { if !$0 { presetError = nil } })) {
            Button("OK") { presetError = nil }
        } message: { Text(presetError ?? "") }
    }

    // MARK: Loading & rendering

    private func load() async {
        analysis = nil; working = nil; saved = nil; preview = nil; cropping = false
        history = []; future = []; histogram = nil; lookPreviews = []; lastChange = .distantPast
        pickingWB = false; showOriginalOnly = false; snapshots = []
        zoom = 1; pan = .zero
        if maskOverlay?.isSpotOverlay == true { maskOverlay = nil }
        let u = url, cache = editor.cache
        let a = await Task.detached(priority: .userInitiated) { cache.analyze(u) }.value
        guard u == url, let a else { return }
        analysis = a
        let r = editor.startingRecipe(for: u, analysis: a)
        working = r; saved = r
        selectedSpot = r.spots.first?.id
    }

    private func renderPreview() async {
        guard var r = working, let a = analysis else { return }
        let uncropped = cropping
        if uncropped { r.crop = nil }
        if preview != nil {
            // Debounce slider drags.
            try? await Task.sleep(for: .milliseconds(90))
            if Task.isCancelled { return }
        }
        let u = url, recipe = r, overlay = maskOverlay, px = previewPixels
        let target = RuleRecipes.targetBrightness(for: a.category, style: r.style)
        let img = await Task.detached(priority: .userInitiated) {
            PhotoRenderer.shared.previewImage(url: u, recipe: recipe, maxPixel: px, targetBrightness: target, overlay: overlay)
        }.value
        if Task.isCancelled || u != url { return }
        if let img {
            preview = img; previewUncropped = uncropped
            if overlay != nil { return } // the red mask tint would skew the histogram
            let h = await Task.detached(priority: .utility) { HistogramData.compute(img) }.value
            if !Task.isCancelled { histogram = h }
        }
    }

    private func renderLookPreviews() async {
        guard showLookStrip, let r = working, let a = analysis else { return }
        try? await Task.sleep(for: .milliseconds(lookPreviews.isEmpty ? 150 : 600))
        if Task.isCancelled { return }
        let u = url
        let target = RuleRecipes.targetBrightness(for: a.category, style: r.style)
        let list = await Task.detached(priority: .utility) {
            PhotoRenderer.shared.lookPreviews(url: u, recipe: r, maxPixel: 200, targetBrightness: target)
        }.value
        if Task.isCancelled || u != url { return }
        lookPreviews = list
    }

    private var filteredLookPreviews: [(EditStyle, CGImage)] {
        let q = lookSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        let list = q.isEmpty ? lookPreviews : lookPreviews.filter {
            $0.0.title.localizedCaseInsensitiveContains(q) || $0.0.family.rawValue.localizedCaseInsensitiveContains(q)
        }
        let favs = Set(editor.settings.favoriteLooks)
        return list.sorted { a, b in
            let fa = favs.contains(a.0.rawValue), fb = favs.contains(b.0.rawValue)
            return fa != fb ? fa : false
        }
    }

    private var lookStrip: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(filteredLookPreviews, id: \.0) { style, img in
                        let isFav = editor.settings.isFavoriteLook(style)
                        Button { lookBinding.wrappedValue = style } label: {
                            VStack(spacing: 3) {
                                ZStack(alignment: .topTrailing) {
                                    Image(decorative: img, scale: 1).resizable().scaledToFill()
                                        .frame(width: 84, height: 58).clipped()
                                        .clipShape(RoundedRectangle(cornerRadius: 4))
                                        .overlay(RoundedRectangle(cornerRadius: 4)
                                            .stroke(working?.style == style ? Color.accentColor : .clear, lineWidth: 2))
                                    if isFav {
                                        Image(systemName: "star.fill").font(.caption2).foregroundStyle(.yellow)
                                            .padding(3)
                                    }
                                }
                                Text(style.title).font(.caption2).lineLimit(1)
                                    .foregroundStyle(working?.style == style ? .white : .white.opacity(0.7))
                            }
                            .frame(width: 84)
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button(isFav ? "Remove from Favourite Looks" : "Add to Favourite Looks (★)") {
                                editor.settings.toggleFavoriteLook(style)
                            }
                        }
                        .id(style)
                    }
                    if lookPreviews.isEmpty {
                        ProgressView().controlSize(.small).padding(20)
                    }
                }
                .padding(.horizontal, 10).padding(.vertical, 8)
            }
            .onChange(of: working?.style) { _, s in if let s { withAnimation { proxy.scrollTo(s, anchor: .center) } } }
        }
        .frame(height: 94)
        .background(Color.black)
        .overlay(alignment: .top) { Divider().opacity(0.4) }
    }

    // MARK: Image area

    @ViewBuilder private var imageArea: some View {
        if showOriginalOnly && isZoomed {
            GeometryReader { geo in
                let maxX = geo.size.width * (zoom - 1) / 2, maxY = geo.size.height * (zoom - 1) / 2
                ThumbnailView(url: url, maxPixel: previewPixels)
                    .frame(width: geo.size.width, height: geo.size.height)
                    .scaleEffect(zoom)
                    .offset(CGSize(width: min(max(pan.width, -maxX), maxX), height: min(max(pan.height, -maxY), maxY)))
                    .frame(width: geo.size.width, height: geo.size.height)
                    .clipped()
            }
            .overlay(alignment: .topLeading) { tag("Before (Original) · \(Int((zoom * 100).rounded()))%").padding(8) }
        } else if showOriginalOnly {
            labeled(ThumbnailView(url: url, maxPixel: 1800), "Before (Original)")
        } else if cropping, let preview, previewUncropped {
            Image(decorative: preview, scale: 1).resizable().scaledToFit()
                .overlay {
                    CropOverlay(crop: $cropDraft,
                                aspect: aspect.ratio(image: CGSize(width: preview.width, height: preview.height)),
                                imageSize: CGSize(width: preview.width, height: preview.height))
                }
                .padding(24)
        } else if pickingWB, let preview {
            GeometryReader { geo in
                let imgSize = CGSize(width: preview.width, height: preview.height)
                let fit = CropOverlay.fitRect(imgSize, in: geo.size)
                ZStack {
                    Image(decorative: preview, scale: 1).resizable().scaledToFit()
                        .frame(width: geo.size.width, height: geo.size.height)
                }
                .overlay(alignment: .topLeading) {
                    tag("Click a neutral grey / white area to set White Balance").padding(8)
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onEnded { v in
                    let nx = min(max((v.location.x - fit.minX) / max(fit.width, 1), 0), 1)
                    let ny = min(max((v.location.y - fit.minY) / max(fit.height, 1), 0), 1)
                    if let shift = PhotoRenderer.eyedropperWhiteBalance(in: preview, point: CGPoint(x: nx, y: ny)),
                       var r = working {
                        r.temperature = min(max(r.temperature + shift.dTemperature, -2000), 2000)
                        r.tint = min(max(r.tint + shift.dTint, -50), 50)
                        working = r
                    }
                    pickingWB = false
                })
            }
        } else if let preview, !cropping, isZoomed, !showsSpotOverlay {
            zoomedView(preview)
        } else if let preview, !cropping, showsSpotOverlay, let id = selectedSpot {
            Image(decorative: preview, scale: 1).resizable().scaledToFit()
                .overlay {
                    SpotOverlay(spot: spotBinding(id), imageSize: CGSize(width: preview.width, height: preview.height),
                                shown: previewUncropped ? CGRect(x: 0, y: 0, width: 1, height: 1)
                                    : (working?.crop ?? CGRect(x: 0, y: 0, width: 1, height: 1)))
                }
                .overlay(alignment: .topLeading) { tag("Drag to place the spot · square handles resize").padding(8) }
                .padding(12)
        } else if let preview, !cropping, showClipping {
            Image(decorative: preview, scale: 1).resizable().scaledToFit()
                .overlay {
                    if let o = histogram?.clippingOverlay { Image(decorative: o, scale: 1).resizable().scaledToFit() }
                }
                .overlay(alignment: .topLeading) { tag("Clipping: red = highlights, blue = shadows").padding(8) }
        } else if let preview, !cropping {
            if sideBySide || (working?.changesGeometry ?? false) {
                // Landscape photos stack (before above after) so each gets the full width.
                let layout = preview.width > preview.height
                    ? AnyLayout(VStackLayout(spacing: 2)) : AnyLayout(HStackLayout(spacing: 2))
                layout {
                    labeled(ThumbnailView(url: url, maxPixel: 1800), "Before")
                    labeled(Image(decorative: preview, scale: 1).resizable().scaledToFit(), "After")
                }
            } else {
                splitView(before: url, after: preview)
            }
        } else {
            ZStack {
                ThumbnailView(url: url, maxPixel: 1800)
                ProgressView(cropping ? "Preparing crop…" : "Rendering…")
                    .padding().background(.regularMaterial, in: .rect(cornerRadius: 8))
            }
        }
    }

    private var isZoomed: Bool { zoom > 1.01 }
    /// Pinch / double-click zoom is off while cropping, picking white balance or placing a spot.
    private var zoomGesturesActive: Bool { !cropping && !pickingWB && !showsSpotOverlay }

    /// Preview resolution: more pixels while zoomed in, so detail is real, not enlarged.
    private var previewPixels: Int { zoom <= 1.01 ? 1600 : zoom <= 2.01 ? 3200 : 5000 }

    private func setZoom(_ z: CGFloat) {
        zoom = min(max(z, 1), 8)
        if zoom <= 1.01 { zoom = 1; pan = .zero }
    }

    /// Pinch to zoom (on any view of the photo).
    private var magnify: some Gesture {
        MagnifyGesture()
            .onChanged { v in
                if zoomBase == nil { zoomBase = zoom }
                setZoom(zoomBase! * v.magnification)
            }
            .onEnded { _ in zoomBase = nil }
    }

    /// The photo zoomed in: drag to pan, double-click to fit. Shows the original while "Original" is on.
    /// The photo zoomed in. In side-by-side mode both Before and After are zoomed and panned together,
    /// so they always show the same spot. Drag to pan, double-click to fit.
    @ViewBuilder private func zoomedView(_ preview: CGImage) -> some View {
        let after = ZStack {
            Image(decorative: preview, scale: 1).resizable().scaledToFit()
            if showClipping, let o = histogram?.clippingOverlay { Image(decorative: o, scale: 1).resizable().scaledToFit() }
        }
        if sideBySide || (working?.changesGeometry ?? false) {
            let layout = preview.width > preview.height
                ? AnyLayout(VStackLayout(spacing: 2)) : AnyLayout(HStackLayout(spacing: 2))
            layout {
                zoomPane(ThumbnailView(url: url, maxPixel: previewPixels), label: "Before")
                zoomPane(after, label: "After · \(Int((zoom * 100).rounded()))%")
            }
        } else {
            zoomPane(after, label: "\(Int((zoom * 100).rounded()))% · drag to move · double-click to fit")
        }
    }

    /// One view of the photo at the shared zoom and pan.
    private func zoomPane<V: View>(_ content: V, label: String) -> some View {
        GeometryReader { geo in
            let maxX = geo.size.width * (zoom - 1) / 2, maxY = geo.size.height * (zoom - 1) / 2
            let offset = CGSize(width: min(max(pan.width, -maxX), maxX), height: min(max(pan.height, -maxY), maxY))
            content
                .frame(width: geo.size.width, height: geo.size.height)
                .scaleEffect(zoom)
                .offset(offset)
                .frame(width: geo.size.width, height: geo.size.height)
                .clipped()
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 1)
                    .onChanged { v in
                        if panStart == nil { panStart = offset }
                        pan = CGSize(width: panStart!.width + v.translation.width, height: panStart!.height + v.translation.height)
                    }
                    .onEnded { _ in
                        panStart = nil
                        pan = CGSize(width: min(max(pan.width, -maxX), maxX), height: min(max(pan.height, -maxY), maxY))
                    })
                .overlay(alignment: .topLeading) { tag(label).padding(8) }
        }
    }

    /// The Advanced tab's Selective Editing page is open with a spot selected.
    private var showsSpotOverlay: Bool {
        inspectorTab == .advanced && advancedPage == .selective
            && working?.spots.contains { $0.id == selectedSpot } == true
    }

    private func spotBinding(_ id: UUID) -> Binding<SelectiveSpot> {
        Binding(get: { working?.spots.first { $0.id == id } ?? SelectiveSpot() },
                set: { v in
                    guard let i = working?.spots.firstIndex(where: { $0.id == id }) else { return }
                    working?.spots[i] = v
                })
    }

    private func labeled<V: View>(_ v: V, _ text: String) -> some View {
        v.frame(maxWidth: .infinity, maxHeight: .infinity).overlay(alignment: .topLeading) { tag(text).padding(8) }
    }

    /// Both images drawn in the same frame; the edited one is revealed left of the divider.
    private func splitView(before: URL, after: CGImage) -> some View {
        GeometryReader { geo in
            ZStack {
                ThumbnailView(url: before, maxPixel: 1800)
                Image(decorative: after, scale: 1).resizable().scaledToFit()
                    .frame(width: geo.size.width, height: geo.size.height)
                    .mask(alignment: .leading) { Rectangle().frame(width: geo.size.width * split) }
                Rectangle().fill(.white).frame(width: 2)
                    .position(x: geo.size.width * split, y: geo.size.height / 2)
                    .shadow(radius: 2)
                Circle().fill(.white).frame(width: 26, height: 26)
                    .overlay(Image(systemName: "arrow.left.and.right").font(.caption.bold()).foregroundStyle(.black))
                    .position(x: geo.size.width * split, y: geo.size.height / 2)
            }
            .overlay(alignment: .topLeading) { tag("After").padding(8) }
            .overlay(alignment: .topTrailing) { tag("Before").padding(8) }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                split = min(max(v.location.x / max(geo.size.width, 1), 0), 1)
            })
        }
    }

    private func tag(_ t: String) -> some View {
        Text(t).font(.caption.bold()).padding(.horizontal, 6).padding(.vertical, 2)
            .background(.black.opacity(0.6), in: Capsule()).foregroundStyle(.white)
    }

    // MARK: Inspector

    /// The same set of sliders for the subject or the background.
    @ViewBuilder private func regionSliders(subject: Bool) -> some View {
        let k = Self.regionKeys(subject: subject)
        AdjustSlider(title: "Exposure", value: bind(k.exposure, 0), range: -2...2, format: { String(format: "%+.2f EV", $0) })
        AdjustSlider(title: "Contrast", value: bind(k.contrast, 0), range: -50...50)
        AdjustSlider(title: "Highlights", value: bind(k.highlights, 0), range: -100...100)
        AdjustSlider(title: "Shadows", value: bind(k.shadows, 0), range: -100...100)
        AdjustSlider(title: "Temperature", value: bind(k.temperature, 0), range: -2000...2000,
                     format: { "\($0 >= 0.5 ? "+" : "")\(Int($0.rounded())) K" })
        AdjustSlider(title: "Tint", value: bind(k.tint, 0), range: -50...50)
        AdjustSlider(title: "Vibrance", value: bind(k.vibrance, 0), range: -50...80)
        AdjustSlider(title: "Saturation", value: bind(k.saturation, 0), range: -100...100)
        AdjustSlider(title: "Clarity", value: bind(k.clarity, 0), range: -100...100)
        AdjustSlider(title: "Texture", value: bind(k.texture, 0), range: -100...100)
    }

    private struct RegionKeys {
        let exposure, contrast, highlights, shadows, temperature, tint, vibrance, saturation, clarity, texture: WritableKeyPath<EditRecipe, Double>
        var all: [WritableKeyPath<EditRecipe, Double>] {
            [exposure, contrast, highlights, shadows, temperature, tint, vibrance, saturation, clarity, texture]
        }
    }

    private static func regionKeys(subject: Bool) -> RegionKeys {
        subject
            ? RegionKeys(exposure: \.subjectExposure, contrast: \.subjectContrast, highlights: \.subjectHighlights,
                         shadows: \.subjectShadows, temperature: \.subjectTemperature, tint: \.subjectTint,
                         vibrance: \.subjectVibrance, saturation: \.subjectSaturation, clarity: \.subjectClarity,
                         texture: \.subjectTexture)
            : RegionKeys(exposure: \.backgroundExposure, contrast: \.backgroundContrast, highlights: \.backgroundHighlights,
                         shadows: \.backgroundShadows, temperature: \.backgroundTemperature, tint: \.backgroundTint,
                         vibrance: \.backgroundVibrance, saturation: \.backgroundSaturation, clarity: \.backgroundClarity,
                         texture: \.backgroundTexture)
    }

    private func resetRegion(subject: Bool) {
        guard var r = working else { return }
        for kp in Self.regionKeys(subject: subject).all { r[keyPath: kp] = 0 }
        if !subject { r.backgroundBlur = 0 }
        working = r
    }

    /// "Show mask": one region at a time; preview only.
    private func overlayBinding(_ region: MaskOverlay) -> Binding<Bool> {
        Binding(get: { maskOverlay == region }, set: { maskOverlay = $0 ? region : nil })
    }

    private func bind<T>(_ kp: WritableKeyPath<EditRecipe, T>, _ fallback: T) -> Binding<T> {
        Binding(get: { working?[keyPath: kp] ?? fallback }, set: { working?[keyPath: kp] = $0 })
    }

    private var lookBinding: Binding<EditStyle> {
        Binding(get: { working?.style ?? .natural }, set: { s in
            guard var r = working else { return }
            RuleRecipes.applyStyle(s, to: &r)
            r.lookStrength = 1
            working = r
        })
    }

    private func band(_ kp: WritableKeyPath<EditRecipe, [Double]>, _ k: Int) -> Binding<Double> {
        Binding(get: {
            let a = working?[keyPath: kp] ?? []
            return k < a.count ? a[k] : 0
        }, set: { v in
            guard var r = working else { return }
            var a = r[keyPath: kp]
            if a.count < 8 { a += Array(repeating: 0, count: 8 - a.count) }
            a[k] = v
            r[keyPath: kp] = a.allSatisfy { $0 == 0 } ? [] : a
            working = r
        })
    }

    private var inspector: some View {
        ScrollView {
            if working == nil {
                ProgressView().padding(40)
            } else {
                VStack(alignment: .leading, spacing: 14) {
                    if let histogram {
                        HistogramView(data: histogram).frame(height: 74)
                    }
                    Picker("Panel", selection: $inspectorTab) {
                        ForEach(InspectorTab.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented).labelsHidden()
                    .onChange(of: inspectorTab) { _, t in
                        if t == .basic, maskOverlay?.isSpotOverlay == true { maskOverlay = nil }
                    }
                    if inspectorTab == .advanced {
                        AdvancedInspector(working: $working, selectedSpot: $selectedSpot, maskOverlay: $maskOverlay,
                                          isRAW: PhotoRenderer.isRAW(url), onLUTsChanged: { lutNames = LUTLibrary.names() })
                    } else {
                    if editor.settings.aiEnabled {
                        panel("Ask AI") { aiControls }
                    }
                    panel("Look") {
                        HStack(spacing: 6) {
                            Picker("Look", selection: lookBinding) {
                                let favs = editor.settings.favoriteStyles
                                if !favs.isEmpty {
                                    Section("★ Favourites") {
                                        ForEach(favs) { Text("★ " + $0.title).tag($0) }
                                    }
                                }
                                ForEach(EditStyle.Family.allCases) { fam in
                                    Section(fam.rawValue) { ForEach(fam.styles) { Text($0.title).tag($0) } }
                                }
                            }
                            .labelsHidden()
                            if let curStyle = working?.style {
                                let isFav = editor.settings.isFavoriteLook(curStyle)
                                Button {
                                    editor.settings.toggleFavoriteLook(curStyle)
                                } label: {
                                    Image(systemName: isFav ? "star.fill" : "star")
                                        .foregroundStyle(isFav ? .yellow : .secondary)
                                }
                                .buttonStyle(.borderless)
                                .help(isFav ? "Remove from Favourite Looks" : "Add to Favourite Looks")
                            }
                        }
                        TextField("Filter looks…", text: $lookSearch)
                            .textFieldStyle(.roundedBorder)
                            .controlSize(.small)
                        AdjustSlider(title: "Strength", value: bind(\.lookStrength, 1), range: 0...1.5, neutral: 1,
                                     format: { "\(Int(($0 * 100).rounded()))%" })
                        lutControls
                    }
                    panel("Light") {
                        Toggle("Auto exposure", isOn: bind(\.autoExposure, true))
                            .help("Brings every photo to a consistent brightness before your exposure setting")
                        AdjustSlider(title: "Exposure", value: bind(\.exposure, 0), range: -2...2,
                                     format: { String(format: "%+.2f EV", $0) })
                        AdjustSlider(title: "Contrast", value: bind(\.contrast, 0), range: -50...50)
                        AdjustSlider(title: "Midtone Contrast", value: bind(\.midtoneContrast, 0), range: -50...50)
                        AdjustSlider(title: "Highlights", value: bind(\.highlights, 0), range: -100...100)
                        AdjustSlider(title: "Highlight Roll-Off", value: bind(\.highlightRollOff, 0), range: 0...100)
                            .help("Smooth filmic shoulder compression on bright highlights")
                        AdjustSlider(title: "Shadows", value: bind(\.shadows, 0), range: -100...100)
                        AdjustSlider(title: "Auto Tone", value: bind(\.autoTone, 0), range: 0...100)
                            .help("Sets black and white points for this photo and opens deep shadows")
                        AdjustSlider(title: "Sky & Highlight Recovery", value: bind(\.skyRecovery, 0), range: 0...100)
                            .help("Brings back bright skies and clouds; the ground keeps its light")
                        AdjustSlider(title: "Whites", value: bind(\.whites, 0), range: -100...100)
                        AdjustSlider(title: "Blacks", value: bind(\.blacks, 0), range: -100...100)
                    }
                    panel("Tone Curve") {
                        Picker("Channel", selection: $curveChannel) {
                            ForEach(CurveChannel.allCases) { Text($0.rawValue).tag($0) }
                        }
                        .pickerStyle(.segmented).labelsHidden()
                        CurveEditor(values: bind(curveChannel.keyPath, nil), color: curveChannel.color)
                        Button("Reset All Curves") {
                            working?.curve = nil; working?.curveRed = nil; working?.curveGreen = nil; working?.curveBlue = nil
                        }
                        .disabled(working?.curve == nil && working?.curveRed == nil && working?.curveGreen == nil && working?.curveBlue == nil)
                    }
                    panel("Colour") {
                        HStack {
                            Toggle(isOn: $pickingWB) {
                                Label("WB Eyedropper", systemImage: "eyedropper")
                            }
                            .toggleStyle(.button)
                            .controlSize(.small)
                            .help("Click a neutral grey or white area in the photo to neutralise colour cast")
                            Spacer()
                        }
                        AdjustSlider(title: "Temperature", value: bind(\.temperature, 0), range: -2000...2000,
                                     format: { "\($0 >= 0.5 ? "+" : "")\(Int($0.rounded())) K" })
                        AdjustSlider(title: "Tint", value: bind(\.tint, 0), range: -50...50)
                        AdjustSlider(title: "Auto White Balance", value: bind(\.autoWhiteBalance, 0), range: 0...100)
                            .help("Removes the colour cast measured on grey areas; Temperature and Tint shift on top")
                        AdjustSlider(title: "Vibrance", value: bind(\.vibrance, 0), range: -50...80)
                        AdjustSlider(title: "Saturation", value: bind(\.saturation, 0), range: -50...50)
                    }
                    panel("Colour Mixer") {
                        Picker("Mode", selection: $hslMode) {
                            Text("Hue").tag(0); Text("Saturation").tag(1); Text("Luminance").tag(2)
                        }
                        .pickerStyle(.segmented).labelsHidden()
                        let kp: WritableKeyPath<EditRecipe, [Double]> = [\EditRecipe.hslHue, \.hslSaturation, \.hslLuminance][hslMode]
                        ForEach(0..<8, id: \.self) { k in
                            AdjustSlider(title: EditRecipe.hslBands[k], value: band(kp, k), range: -100...100)
                                .tint(Color(hue: AdjustBandHue.hue(k), saturation: 0.75, brightness: 0.85))
                        }
                        Button("Reset Mixer") { working?.hslHue = []; working?.hslSaturation = []; working?.hslLuminance = [] }
                    }
                    panel("Colour Grading") {
                        HueSlider(title: "Shadows", hue: bind(\.gradeShadowHue, 220))
                        AdjustSlider(title: "Amount", value: bind(\.gradeShadowSat, 0), range: 0...100)
                        HueSlider(title: "Midtones", hue: bind(\.gradeMidHue, 40))
                        AdjustSlider(title: "Amount", value: bind(\.gradeMidSat, 0), range: 0...100)
                        HueSlider(title: "Highlights", hue: bind(\.gradeHighlightHue, 45))
                        AdjustSlider(title: "Amount", value: bind(\.gradeHighlightSat, 0), range: 0...100)
                        AdjustSlider(title: "Balance", value: bind(\.gradeBalance, 0), range: -100...100)
                    }
                    panel("Detail") {
                        AdjustSlider(title: "Texture", value: bind(\.texture, 0), range: -100...100)
                        AdjustSlider(title: "Clarity", value: bind(\.clarity, 0), range: 0...100)
                        AdjustSlider(title: "Dehaze", value: bind(\.dehaze, 0), range: -100...100)
                        AdjustSlider(title: "Sharpen", value: bind(\.sharpen, 0), range: 0...100)
                        AdjustSlider(title: "Sharpen Masking", value: bind(\.sharpenMasking, 0), range: 0...100)
                            .help("Sharpen edges only; higher keeps skies, skin and noise smooth")
                        AdjustSlider(title: "Noise Reduction", value: bind(\.noiseReduction, 0), range: 0...100)
                        AdjustSlider(title: "Defringe (CA)", value: bind(\.defringe, 0), range: 0...100)
                            .help("Suppresses purple/cyan chromatic aberration along high-contrast edges")
                    }
                    panel("Effects") {
                        AdjustSlider(title: "Vignette", value: bind(\.vignette, 0), range: 0...100)
                        AdjustSlider(title: "Grain", value: bind(\.grain, 0), range: 0...100)
                        AdjustSlider(title: "Grain Size", value: bind(\.grainSize, 30), range: 0...100, neutral: 30)
                        AdjustSlider(title: "Lens Distortion", value: bind(\.lensDistortion, 0), range: -50...50)
                            .help("Correct barrel (−) or pincushion (+) lens distortion")
                    }
                    panel("Subject") {
                        Picker("Subject", selection: bind(\.subjectMask, 0)) {
                            Text("Automatic").tag(0); Text("People").tag(1); Text("Main Subject").tag(2)
                        }
                        .help("What counts as the subject; the background is everything else. Found on-device (Vision).")
                        Toggle("Show mask", isOn: overlayBinding(.subject))
                        regionSliders(subject: true)
                        Button("Reset Subject") { resetRegion(subject: true) }
                            .disabled(!(working?.hasSubjectAdjustments ?? false))
                    }
                    panel("Background") {
                        Toggle("Show mask", isOn: overlayBinding(.background))
                        regionSliders(subject: false)
                        AdjustSlider(title: "Blur (bokeh)", value: bind(\.backgroundBlur, 0), range: 0...100)
                        Button("Reset Background") { resetRegion(subject: false) }
                            .disabled(!(working?.hasBackgroundAdjustments ?? false))
                    }
                    panel("Radial Filter") {
                        Toggle("Show mask", isOn: overlayBinding(.radial))
                        Toggle("Affect inside (spotlight)", isOn: bind(\.radialInvert, false))
                        AdjustSlider(title: "Exposure", value: bind(\.radialExposure, 0), range: -2...2,
                                     format: { String(format: "%+.2f EV", $0) })
                        AdjustSlider(title: "Contrast", value: bind(\.radialContrast, 0), range: -50...50)
                        AdjustSlider(title: "Saturation", value: bind(\.radialSaturation, 0), range: -100...100)
                        AdjustSlider(title: "Radius", value: bind(\.radialRadius, 0.4), range: 0.05...1.0, neutral: 0.4,
                                     format: { "\(Int(($0 * 100).rounded()))%" })
                        AdjustSlider(title: "Feather", value: bind(\.radialFeather, 50), range: 0...100, neutral: 50)
                        AdjustSlider(title: "Centre X", value: bind(\.radialCenterX, 0.5), range: 0...1, neutral: 0.5,
                                     format: { "\(Int(($0 * 100).rounded()))%" })
                        AdjustSlider(title: "Centre Y", value: bind(\.radialCenterY, 0.5), range: 0...1, neutral: 0.5,
                                     format: { "\(Int(($0 * 100).rounded()))%" })
                        Button("Reset Radial") {
                            working?.radialExposure = 0; working?.radialContrast = 0; working?.radialSaturation = 0
                            working?.radialCenterX = 0.5; working?.radialCenterY = 0.5; working?.radialRadius = 0.4
                            working?.radialFeather = 50; working?.radialInvert = false
                        }
                        .disabled(!(working?.hasRadialAdjustments ?? false))
                    }
                    panel("Sky & Skin") {
                        Text("Sky (graduated)").font(.subheadline.bold())
                        AdjustSlider(title: "Exposure", value: bind(\.skyExposure, 0), range: -2...2,
                                     format: { String(format: "%+.2f EV", $0) })
                        AdjustSlider(title: "Saturation", value: bind(\.skySaturation, 0), range: -100...100)
                        AdjustSlider(title: "Coverage", value: bind(\.skyCoverage, 45), range: 10...90, neutral: 45,
                                     format: { "\(Int($0.rounded()))%" })
                        AdjustSlider(title: "Angle", value: bind(\.skyAngle, 0), range: -180...180,
                                     format: { "\(Int($0.rounded()))°" })
                        Text("Portrait").font(.subheadline.bold())
                        AdjustSlider(title: "Skin Smoothing", value: bind(\.skinSmoothing, 0), range: 0...100)
                    }
                    panel("Crop & Rotate") { cropControls }
                    }
                }
                .padding(14)
            }
        }
        .disabled(analysis == nil)
    }

    private func panel<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                if collapsed.contains(title) { collapsed.remove(title) } else { collapsed.insert(title) }
            } label: {
                HStack {
                    Text(title).font(.headline)
                    Spacer()
                    Image(systemName: collapsed.contains(title) ? "chevron.right" : "chevron.down")
                        .font(.caption.bold()).foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if !collapsed.contains(title) { content() }
        }
    }

    @ViewBuilder private var aiControls: some View {
        TextField("e.g. warmer and moodier, brighten the subject", text: $aiInstruction, axis: .vertical)
            .lineLimit(1...3)
            .onSubmit { runAI() }
        HStack {
            if aiWorking { ProgressView().controlSize(.small); Text("Asking…").font(.caption).foregroundStyle(.secondary) }
            Spacer()
            Button("Apply") { runAI() }
                .disabled(aiInstruction.trimmingCharacters(in: .whitespaces).isEmpty || aiWorking || working == nil)
        }
        if let e = editor.lastAIError {
            Text(e).font(.caption).foregroundStyle(.orange).lineLimit(8).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func runAI() {
        guard let r = working, let a = analysis, !aiWorking else { return }
        let text = aiInstruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        aiWorking = true
        let u = url
        Task {
            let result = await editor.aiAdjust(u, recipe: r, analysis: a, instruction: text)
            aiWorking = false
            if let result, u == url { working = result }
        }
    }

    @ViewBuilder private var lutControls: some View {
        Picker("LUT", selection: Binding(get: { working?.lutName ?? "" },
                                         set: { working?.lutName = $0.isEmpty ? nil : $0; if $0.isEmpty { working?.lutAmount = 1 } })) {
            Text("None").tag("")
            ForEach(lutNames, id: \.self) { Text($0).tag($0) }
        }
        if working?.lutName != nil {
            AdjustSlider(title: "LUT Amount", value: bind(\.lutAmount, 1), range: 0...1, neutral: 1,
                         format: { "\(Int(($0 * 100).rounded()))%" })
        }
        HStack {
            Button("Import LUT…") { importLUT() }
            if let n = working?.lutName {
                Button("Delete") { LUTLibrary.remove(n); working?.lutName = nil; lutNames = LUTLibrary.names() }
                    .help("Removes \(n).cube from the LUT library")
            }
        }
        .controlSize(.small)
    }

    private func importLUT() {
        let p = NSOpenPanel()
        p.allowsMultipleSelection = true
        p.allowedContentTypes = [.init(filenameExtension: "cube") ?? .data]
        guard p.runModal() == .OK else { return }
        var last: String?
        for u in p.urls {
            do { last = try LUTLibrary.importCube(from: u) } catch { presetError = error.localizedDescription }
        }
        lutNames = LUTLibrary.names()
        if let last { working?.lutName = last; working?.lutAmount = 1 }
    }

    private func undo() {
        guard let prev = history.popLast(), let cur = working else { return }
        future.append(cur)
        restoring = true
        working = prev
        lastChange = .distantPast
    }

    private func redo() {
        guard let next = future.popLast(), let cur = working else { return }
        history.append(cur)
        restoring = true
        working = next
        lastChange = .distantPast
    }

    @ViewBuilder private var cropControls: some View {
        HStack(spacing: 6) {
            Button { rotate(-1) } label: { Image(systemName: "rotate.left") }.help("Rotate left")
            Button { rotate(1) } label: { Image(systemName: "rotate.right") }.help("Rotate right")
            Button { flip(horizontal: true) } label: { Image(systemName: "arrow.left.and.right.righttriangle.left.righttriangle.right") }
                .help("Flip horizontally")
            Button { flip(horizontal: false) } label: { Image(systemName: "arrow.up.and.down.righttriangle.up.righttriangle.down") }
                .help("Flip vertically")
        }
        .disabled(cropping)
        AdjustSlider(title: "Straighten", value: bind(\.straighten, 0), range: -10...10,
                     format: { String(format: "%+.1f°", $0) })
        if cropping {
            HStack {
                Picker("Aspect", selection: $aspect) {
                    ForEach(CropAspect.allCases) { Text($0.title).tag($0) }
                }
                if aspect.swapped != aspect {
                    Button { aspect = aspect.swapped } label: {
                        Image(systemName: "arrow.triangle.2.circlepath")
                    }
                    .help("Swap crop orientation (portrait ↔ landscape)")
                }
            }
            Text("Drag the corners to resize, the middle to move.").font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("Reset") { aspect = .free; cropDraft = CGRect(x: 0, y: 0, width: 1, height: 1) }
                Button("Auto") {
                    if let c = editor.critiques[url]?.crop ?? analysis.flatMap(QualityScorer.suggestedCrop(for:)) {
                        aspect = .free
                        cropDraft = c
                    }
                }
                .help("Suggest a rule-of-thirds composition crop around the detected subject/face")
                Spacer()
                Button("Cancel") { cropping = false }
                Button("Done") {
                    let full = cropDraft.width * cropDraft.height > 0.97
                    working?.crop = full ? nil : cropDraft
                    cropping = false
                }
                .buttonStyle(.borderedProminent)
            }
        } else {
            HStack {
                Button(working?.crop == nil ? "Crop…" : "Edit Crop…") {
                    cropDraft = working?.crop ?? CGRect(x: 0, y: 0, width: 1, height: 1)
                    aspect = .free
                    cropping = true
                }
                Button("Auto Crop") {
                    if let c = editor.critiques[url]?.crop ?? analysis.flatMap(QualityScorer.suggestedCrop(for:)) {
                        working?.crop = c
                    }
                }
                .help("Apply on-device smart composition crop")
                if working?.crop != nil {
                    Button("Remove Crop") { working?.crop = nil }
                }
            }
        }
    }

    private func rotate(_ d: Int) {
        guard var r = working else { return }
        r.quarterTurns = ((r.quarterTurns + d) % 4 + 4) % 4
        r.crop = nil // the frame changed shape
        working = r
    }

    private func flip(horizontal: Bool) {
        guard var r = working else { return }
        if horizontal {
            r.flipHorizontal.toggle()
            if let c = r.crop { r.crop = CGRect(x: 1 - c.maxX, y: c.minY, width: c.width, height: c.height) }
        } else {
            r.flipVertical.toggle()
            if let c = r.crop { r.crop = CGRect(x: c.minX, y: 1 - c.maxY, width: c.width, height: c.height) }
        }
        working = r
    }

    /// Largest centred normalised rect with this pixel aspect ratio.
    static func maxRect(ratio: Double, image: CGSize) -> CGRect {
        guard image.width > 0, image.height > 0 else { return CGRect(x: 0, y: 0, width: 1, height: 1) }
        var w = 1.0, h = image.width / (ratio * image.height)
        if h > 1 { h = 1; w = ratio * image.height / image.width }
        return CGRect(x: (1 - w) / 2, y: (1 - h) / 2, width: w, height: h)
    }

    // MARK: Bottom bar

    private var bottomBar: some View {
        VStack(spacing: 8) {
            // Row 1: navigation, photo details, view options.
            HStack(spacing: 10) {
                Button { requestStep(-1) } label: { Image(systemName: "chevron.left") }
                    .keyboardShortcut(.leftArrow, modifiers: []).disabled((index ?? 0) <= 0)
                Button { requestStep(1) } label: { Image(systemName: "chevron.right") }
                    .keyboardShortcut(.rightArrow, modifiers: []).disabled(index == nil || index! >= list.count - 1)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(url.lastPathComponent).font(.headline).lineLimit(1).truncationMode(.middle)
                        if dirty {
                            Text("Edited – not saved").font(.caption.bold()).foregroundStyle(.orange)
                                .lineLimit(1).fixedSize()
                        }
                    }
                    if let a = analysis {
                        Text("\(a.category.title) · \(a.topLabels.prefix(4).joined(separator: ", ")) · \(a.lightDescription)")
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                    }
                    if let w = working {
                        Text(w.summary).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                    }
                }
                .frame(minWidth: 160, maxWidth: .infinity, alignment: .leading)
                .layoutPriority(-1)
                Group {
                    // Verbatim: as Markdown, the backslash would disappear.
                    Toggle(isOn: $showOriginalOnly) { Text(verbatim: "Original (\\)") }.toggleStyle(.button)
                        .keyboardShortcut("\\", modifiers: [])
                        .help(Text(verbatim: "Toggle original unedited photo (\\)"))
                    HStack(spacing: 2) {
                        Button { setZoom(zoom / 1.5) } label: { Image(systemName: "minus.magnifyingglass") }
                            .keyboardShortcut("-", modifiers: .command).disabled(!isZoomed).help("Zoom out (⌘−)")
                        Button(isZoomed ? "\(Int((zoom * 100).rounded()))%" : "Fit") { setZoom(isZoomed ? 1 : 2.5) }
                            .keyboardShortcut("0", modifiers: .command).frame(minWidth: 44)
                            .help("Fit the window (⌘0) · pinch or double-click the photo to zoom")
                        Button { setZoom(zoom * 1.5) } label: { Image(systemName: "plus.magnifyingglass") }
                            .keyboardShortcut("=", modifiers: .command).disabled(zoom >= 8).help("Zoom in (⌘=)")
                    }
                    .disabled(cropping)
                    Toggle("Side by side", isOn: $sideBySide).toggleStyle(.checkbox)
                    Toggle("Clipping", isOn: $showClipping).toggleStyle(.checkbox)
                        .help("Show blown highlights (red) and crushed shadows (blue)")
                    Toggle("Looks", isOn: $showLookStrip).toggleStyle(.checkbox)
                        .help("Show every look as a thumbnail strip")
                }
                .lineLimit(1).fixedSize()
            }
            // Row 2: edit actions.
            HStack(spacing: 8) {
                Group {
                    Button { showInfo.toggle() } label: { Image(systemName: "info.circle") }
                        .keyboardShortcut("i", modifiers: [])
                        .help("Photo Info, EXIF & Colour Palette (I)")
                        .popover(isPresented: $showInfo) {
                            PhotoInfoPopover(url: url, item: model.results.first { $0.url == url }, analysis: analysis)
                        }
                    Button { undo() } label: { Image(systemName: "arrow.uturn.backward") }
                        .keyboardShortcut("z").disabled(history.isEmpty).help("Undo (⌘Z)")
                    Button { redo() } label: { Image(systemName: "arrow.uturn.forward") }
                        .keyboardShortcut("z", modifiers: [.command, .shift]).disabled(future.isEmpty).help("Redo (⇧⌘Z)")
                    Menu("Snapshots") {
                        Button("Save Snapshot") {
                            if let working {
                                let name = "Snapshot \(snapshots.count + 1) · \(working.style.title)"
                                snapshots.append((name, working))
                            }
                        }
                        .disabled(working == nil)
                        if !snapshots.isEmpty {
                            Divider()
                            ForEach(Array(snapshots.enumerated()), id: \.offset) { idx, snap in
                                Button(snap.name) { working = snap.recipe }
                            }
                        }
                    }
                    presetsMenu
                    Button("Copy Settings") { editor.clipboard = working }.disabled(working == nil)
                        .keyboardShortcut("c", modifiers: [.command, .shift])
                    Menu("Paste") {
                        ForEach(pasteChoices, id: \.title) { c in
                            Button(c.title) { if let clip = editor.clipboard { working?.paste(clip, groups: c.groups) } }
                        }
                    }
                    .disabled(editor.clipboard == nil || working == nil)
                    revertMenu
                }
                .lineLimit(1).fixedSize()
                Spacer(minLength: 8)
                Group {
                    if let edited = editor.editedURL(for: url) {
                        Button("Reveal") { NSWorkspace.shared.activateFileViewerSelecting([edited]) }
                            .help("Show the exported file in Finder")
                    }
                    Button(editor.isRunning ? "Saving…" : "Save") { save() }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut("s")
                        .disabled(working == nil || editor.isRunning || cropping || (!dirty && editor.editedURL(for: url) != nil))
                        .help("Export the photo with these settings (⌘S)")
                    Button("Close") { requestLeave(nil) }.keyboardShortcut(.cancelAction)
                }
                .lineLimit(1).fixedSize()
            }
        }
        .confirmationDialog("Discard the edit of \(url.lastPathComponent)?", isPresented: $confirmDiscard) {
            Button("Discard Edit", role: .destructive) { discardEdit() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The exported file is moved to the Trash and the saved settings (auto edit, AI or manual) are forgotten. The original file is never changed.")
        }
    }

    private var revertMenu: some View {
        Menu("Revert") {
            Button("Revert to Last Saved") { working = saved }.disabled(!dirty)
            Button("Reset to Original (No Edits)") { resetToOriginal() }
                .help("Show the untouched original: no exposure, tone, colour, look or crop changes")
            Button("Automatic Edit") {
                if let a = analysis { working = RuleRecipes.recipe(for: a, style: nil, autoStraighten: editor.settings.autoStraighten) }
            }
            Button("Previous Saved Edit") {
                if let p = editor.previousRecipe(for: url) { working = p }
            }
            .disabled(editor.previousRecipe(for: url) == nil)
            .help("Loads the edit that was saved before the current one; Save keeps it")
            Divider()
            Button("Discard Saved Edit…") { confirmDiscard = true }
                .disabled(editor.isRunning || (editor.editedURL(for: url) == nil && editor.exportRecipe(for: url) == nil))
                .help("Delete the exported file and forget the auto edit, back to the original")
            if editor.settings.aiEnabled {
                Divider()
                Button("Ask AI Again (saves)") {
                    working = saved
                    editor.reEdit(url, root: model.folder, style: nil, askAI: true)
                }
                .disabled(editor.isRunning)
            }
        }
        .disabled(working == nil)
    }

    /// Every slider back to neutral: the photo exactly as the camera rendered it.
    private func resetToOriginal() {
        working = EditRecipe.original
    }

    private func discardEdit() {
        editor.discardEdits([url])
        let r = EditRecipe.original
        if working != r { restoring = true }
        working = r; saved = r
    }

    private var presetsMenu: some View {
        Menu("Presets") {
            ForEach(PresetStore.shared.presets) { p in
                Button(p.name) { working?.paste(p.recipe, groups: EditGroup.creative) }
            }
            if !PresetStore.shared.presets.isEmpty { Divider() }
            Button("Save Current Settings as Preset…") { presetName = ""; namingPreset = true }
                .disabled(working == nil)
            Menu("Manage") {
                Button("Import Presets…") { importPresets() }
                Button("Export Presets…") { exportPresets() }.disabled(PresetStore.shared.presets.isEmpty)
                if !PresetStore.shared.presets.isEmpty {
                    Menu("Delete") {
                        ForEach(PresetStore.shared.presets) { p in Button(p.name) { PresetStore.shared.delete(p) } }
                    }
                }
            }
        }
        .fixedSize()
    }

    private func importPresets() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.json]
        guard p.runModal() == .OK, let u = p.url else { return }
        do { try PresetStore.shared.importPresets(from: u) } catch { presetError = "Couldn't import: \(error.localizedDescription)" }
    }

    private func exportPresets() {
        let p = NSSavePanel()
        p.allowedContentTypes = [.json]
        p.nameFieldStringValue = "Rawmance Presets.json"
        guard p.runModal() == .OK, let u = p.url else { return }
        do { try PresetStore.shared.export(to: u) } catch { presetError = "Couldn't export: \(error.localizedDescription)" }
    }

    // MARK: Actions

    private func save() {
        guard var r = working else { return }
        r.source = "Manual"
        r = r.clamped()
        working = r; saved = r
        editor.saveManual(url, recipe: r, root: model.folder)
    }

    private func requestStep(_ d: Int) { requestLeave(d) }

    /// nil = close the sheet, a number = move by that many photos.
    private func requestLeave(_ d: Int?) {
        if dirty { pendingLeave = .some(d) } else { pendingLeave = .some(d); leave() }
    }

    private func leave() {
        guard let target = pendingLeave else { return }
        pendingLeave = nil
        cropping = false
        if let d = target {
            if let index, list.indices.contains(index + d) { url = list[index + d] }
        } else {
            compareURL = nil
        }
    }
}

/// Labelled slider; double-click the label to reset.
struct AdjustSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var neutral: Double = 0
    var format: (Double) -> String = { v in
        let i = Int(v.rounded())
        return i > 0 ? "+\(i)" : "\(i)"
    }

    var body: some View {
        VStack(spacing: 1) {
            HStack {
                Text(title)
                Spacer()
                Text(format(value)).monospacedDigit()
                    .foregroundStyle(abs(value - neutral) < 0.005 ? .secondary : .primary)
            }
            .font(.callout)
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { value = neutral }
            .help("Double-click to reset")
            Slider(value: $value, in: range).controlSize(.small)
        }
    }
}

/// Crop rectangle drawn over the image (normalised, top-left origin), with rule-of-thirds guides.
struct CropOverlay: View {
    @Binding var crop: CGRect
    /// Pixel width / height to keep, or nil for free.
    let aspect: Double?
    let imageSize: CGSize
    @State private var start: CGRect?

    var body: some View {
        GeometryReader { geo in
            let fit = Self.fitRect(imageSize, in: geo.size)
            let r = CGRect(x: fit.minX + crop.minX * fit.width, y: fit.minY + crop.minY * fit.height,
                           width: crop.width * fit.width, height: crop.height * fit.height)
            ZStack(alignment: .topLeading) {
                Path { p in p.addRect(fit); p.addRect(r) }
                    .fill(Color.black.opacity(0.55), style: FillStyle(eoFill: true))
                Path { p in
                    for k in 1...2 {
                        let x = r.minX + r.width * CGFloat(k) / 3, y = r.minY + r.height * CGFloat(k) / 3
                        p.move(to: CGPoint(x: x, y: r.minY)); p.addLine(to: CGPoint(x: x, y: r.maxY))
                        p.move(to: CGPoint(x: r.minX, y: y)); p.addLine(to: CGPoint(x: r.maxX, y: y))
                    }
                }
                .stroke(Color.white.opacity(0.55), lineWidth: 0.7)
                Path(r).stroke(Color.white, lineWidth: 1.5)
                Rectangle().fill(Color.white.opacity(0.001))
                    .frame(width: max(r.width, 1), height: max(r.height, 1))
                    .position(x: r.midX, y: r.midY)
                    .gesture(DragGesture(minimumDistance: 1)
                        .onChanged { v in move(v.translation, fit) }
                        .onEnded { _ in start = nil })
                ForEach(0..<4, id: \.self) { i in
                    RoundedRectangle(cornerRadius: 2).fill(Color.white)
                        .frame(width: 14, height: 14).shadow(radius: 1.5)
                        .position(x: i % 2 == 0 ? r.minX : r.maxX, y: i < 2 ? r.minY : r.maxY)
                        .gesture(DragGesture(minimumDistance: 0)
                            .onChanged { v in resize(i, v.translation, fit) }
                            .onEnded { _ in start = nil })
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
    }

    static func fitRect(_ image: CGSize, in size: CGSize) -> CGRect {
        guard image.width > 0, image.height > 0 else { return CGRect(origin: .zero, size: size) }
        let s = min(size.width / image.width, size.height / image.height)
        let w = image.width * s, h = image.height * s
        return CGRect(x: (size.width - w) / 2, y: (size.height - h) / 2, width: w, height: h)
    }

    private func move(_ t: CGSize, _ fit: CGRect) {
        if start == nil { start = crop }
        let s = start!
        let x = min(max(s.minX + t.width / fit.width, 0), 1 - s.width)
        let y = min(max(s.minY + t.height / fit.height, 0), 1 - s.height)
        crop = CGRect(x: x, y: y, width: s.width, height: s.height)
    }

    /// Corner `i`: 0 top-left, 1 top-right, 2 bottom-left, 3 bottom-right. The opposite corner stays put.
    private func resize(_ i: Int, _ t: CGSize, _ fit: CGRect) {
        if start == nil { start = crop }
        let s = start!
        let left = i % 2 == 0, top = i < 2
        let anchor = CGPoint(x: left ? s.maxX : s.minX, y: top ? s.maxY : s.minY)
        let moving = CGPoint(x: (left ? s.minX : s.maxX) + t.width / fit.width,
                             y: (top ? s.minY : s.maxY) + t.height / fit.height)
        let maxW = left ? anchor.x : 1 - anchor.x, maxH = top ? anchor.y : 1 - anchor.y
        let minSide: CGFloat = 0.05
        var w = min(max(left ? anchor.x - moving.x : moving.x - anchor.x, minSide), maxW)
        var h = min(max(top ? anchor.y - moving.y : moving.y - anchor.y, minSide), maxH)
        if let aspect, aspect > 0, imageSize.height > 0 {
            let k = imageSize.width / (CGFloat(aspect) * imageSize.height) // normalised h = w * k
            h = w * k
            if h > maxH { h = maxH; w = h / k }
        }
        crop = CGRect(x: left ? anchor.x - w : anchor.x, y: top ? anchor.y - h : anchor.y, width: w, height: h)
    }
}

/// Hue of each colour-mixer band (for slider tints).
enum AdjustBandHue {
    static func hue(_ k: Int) -> Double { [0, 30, 60, 120, 180, 240, 270, 300][k] / 360 }
}
