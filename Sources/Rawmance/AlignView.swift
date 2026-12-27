import SwiftUI
import AppKit
import RawmanceCore

/// Align tab: box an object (the ball) once, find it in every photo, and crop each photo so the
/// object sits on the same spot: slides for a presentation, or a slideshow video.
struct AlignView: View {
    @Environment(AppModel.self) private var model
    @State private var align = AlignModel.shared
    @State private var filter: Filter = .all
    @State private var sheet: SheetState?
    @State private var playing = false
    /// Photos the current request is limited to (from "Align on This Object…" with a selection).
    @State private var scope: Set<URL>?

    enum Filter: String, CaseIterable, Identifiable {
        case all, ready, unsure, edge, tooSmall, notFound, excluded
        var id: String { rawValue }
        var title: String {
            switch self {
            case .all: "All"
            case .ready: "Ready"
            case .unsure: "Not sure"
            case .edge: "Too close to edge"
            case .tooSmall: "Too far away"
            case .notFound: "Not found"
            case .excluded: "Excluded"
            }
        }
        func matches(_ s: AlignSession.Status) -> Bool {
            switch self {
            case .all: true
            case .ready: s == .ready
            case .unsure: s == .unsure
            case .edge: s == .tooCloseToEdge
            case .tooSmall: s == .tooSmall
            case .notFound: s == .notFound || s == .pending
            case .excluded: s == .excluded
            }
        }
    }

    /// The box sheet: choosing the object, or checking / fixing photos one by one.
    struct SheetState: Identifiable {
        enum Kind { case object, fix }
        var kind: Kind
        var urls: [URL]
        var start: URL
        var id: String { "\(kind)-\(start.path)" }
    }

    /// Folder photos in shot order (capture time, then name).
    private var photos: [ShotPhoto] {
        let all = model.results.map { ShotPhoto(url: $0.url, date: $0.captureDate) }
            .filter { scope?.contains($0.url) ?? true }
        return all.sorted { ($0.date ?? 0, $0.url.lastPathComponent) < ($1.date ?? 0, $1.url.lastPathComponent) }
    }

    private var width: Int { max(2, min(6, model.parallelReads)) }

    var body: some View {
        HStack(spacing: 0) {
            Group {
                if model.results.isEmpty {
                    placeholder(model.folder == nil ? "Choose a folder and scan it first." : "Scan the folder first (⌘R).")
                } else if !align.hasObject {
                    ObjectPicker(photos: photos) { url in sheet = SheetState(kind: .object, urls: photos.map(\.url), start: url) }
                } else {
                    results
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            if align.hasObject {
                Divider()
                AlignSidebar(photos: photos, width: width, scope: $scope, playing: $playing,
                             changeObject: {
                                 let start = align.session?.references.first?.url ?? photos.first?.url
                                 if let start { sheet = SheetState(kind: .object, urls: photos.map(\.url), start: start) }
                             })
                    .frame(width: 310)
            }
        }
        .onAppear { align.open(folder: model.folder); takeRequest() }
        .onChange(of: model.folder) { _, f in align.open(folder: f); scope = nil }
        .onChange(of: model.alignRequest) { _, _ in takeRequest() }
        .sheet(item: $sheet) { s in
            ObjectBoxSheet(kind: s.kind, urls: s.urls, current: s.start) { sheet = nil }
                .environment(model)
        }
        .sheet(isPresented: $playing) {
            SlideshowSheet(slides: align.slides(photos), session: align.session ?? AlignSession(folder: ""))
        }
        .alert("Align", isPresented: Binding(get: { align.message != nil }, set: { if !$0 { align.message = nil } })) {
            Button("OK") { align.message = nil }
        } message: { Text(align.message ?? "") }
    }

    private func takeRequest() {
        guard let r = model.alignRequest else { return }
        model.alignRequest = nil
        align.open(folder: model.folder)
        let only = r.scope.map(Set.init)
        scope = only
        let urls = model.results.map { ShotPhoto(url: $0.url, date: $0.captureDate) }
            .filter { only?.contains($0.url) ?? true }
            .sorted { ($0.date ?? 0, $0.url.lastPathComponent) < ($1.date ?? 0, $1.url.lastPathComponent) }
            .map(\.url)
        sheet = SheetState(kind: .object, urls: urls, start: r.url)
    }

    private func placeholder(_ text: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: "scope").font(.system(size: 44)).foregroundStyle(.tertiary)
            Text(text).foregroundStyle(.secondary)
        }
    }

    // MARK: Results grid

    @ViewBuilder private var results: some View {
        let session = align.session
        let rows: [(ShotPhoto, AlignSession.Status, CGRect?)] = photos.map { p in
            let (st, crop) = session?.status(p.url.path) ?? (.pending, nil)
            return (p, st, crop)
        }
        let shown = rows.filter { filter.matches($0.1) }
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                ForEach(Filter.allCases) { f in
                    let n = rows.filter { f.matches($0.1) }.count
                    if f == .all || n > 0 {
                        Button { filter = f } label: { Text("\(f.title) \(n)").monospacedDigit() }
                            .buttonStyle(.bordered)
                            .tint(filter == f ? .accentColor : nil)
                            .controlSize(.small)
                    }
                }
                Spacer()
                if scope != nil {
                    Button("Show All Photos") { scope = nil }.controlSize(.small)
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            Divider()
            if shown.isEmpty {
                placeholder(filter == .all ? "Press Find in the sidebar." : "No photos here.")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 12)], spacing: 12) {
                        ForEach(shown, id: \.0.url) { p, st, crop in
                            AlignCard(url: p.url, status: st, crop: crop, session: session,
                                      onOpen: { sheet = SheetState(kind: .fix, urls: shown.map(\.0.url), start: p.url) })
                        }
                    }
                    .padding(12)
                }
            }
        }
    }
}

// MARK: - Choosing the object

/// First step: pick a photo that shows the object.
private struct ObjectPicker: View {
    let photos: [ShotPhoto]
    let onPick: (URL) -> Void

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Pick a photo that shows the object to follow (e.g. the ball)").font(.title3.weight(.semibold))
                Text("Then drag a box around it. It will be found in the other photos, and every photo cropped so it sits on the same spot: slides where the ball never jumps.")
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            Divider()
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: 8)], spacing: 8) {
                    ForEach(photos, id: \.url) { p in
                        ThumbnailView(url: p.url, maxPixel: 360)
                            .frame(height: 120).frame(maxWidth: .infinity)
                            .background(.black.opacity(0.85))
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                            .contentShape(Rectangle())
                            .onTapGesture { onPick(p.url) }
                            .help(p.url.lastPathComponent)
                    }
                }
                .padding(12)
            }
        }
    }
}

// MARK: - Sidebar

private struct AlignSidebar: View {
    let photos: [ShotPhoto]
    let width: Int
    @Binding var scope: Set<URL>?
    @Binding var playing: Bool
    let changeObject: () -> Void
    @State private var align = AlignModel.shared

    var body: some View {
        let s = align.session ?? AlignSession(folder: "")
        let slides = align.slides(photos)
        let unsure = photos.filter { s.status($0.url.path).0 == .unsure }.count
        let searched = photos.contains { s.photos[$0.url.path]?.searched ?? false }
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                section("Object") {
                    HStack(spacing: 10) {
                        if let ref = s.references.first {
                            ObjectThumb(url: ref.url, box: ref.box).frame(width: 64, height: 64)
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            Button("Change Object…", action: changeObject)
                            Button("Start Over") { align.startOver() }
                                .help("Forget the object, the fixes and what was found in this folder")
                            if s.references.count > 1 {
                                Text("Learned from \(s.references.count - 1) fix\(s.references.count == 2 ? "" : "es")")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                section("Slide") { SlideSettings() }
                section("Find") {
                    if align.isFinding {
                        ProgressView(value: Double(align.findDone), total: Double(max(align.findTotal, 1)))
                        HStack {
                            Text("\(align.isMeasuring ? "Measuring the ball" : "Looking")… \(align.findDone) / \(align.findTotal)").monospacedDigit()
                            Spacer()
                            Button("Stop") { align.stopFinding() }
                        }
                        .font(.callout)
                    } else {
                        Button {
                            align.find(in: photos, width: width, redo: false)
                        } label: {
                            Label(searched ? "Find in New Photos" : "Find in \(photos.count) Photos", systemImage: "scope")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(align.references.isEmpty)
                        if searched {
                            Button {
                                align.find(in: photos, width: width, redo: true)
                            } label: { Text("Find Again Using My Fixes").frame(maxWidth: .infinity) }
                                .disabled(align.references.isEmpty)
                                .help("Looks again at every photo you haven't fixed by hand, using your fixes as extra examples of the object")
                        }
                        if align.buildingReferences { Text("Preparing…").font(.caption).foregroundStyle(.secondary) }
                    }
                    if unsure > 0 {
                        Text("\(unsure) not sure: check them (click a card, ↩ if right) or they are left out.")
                            .font(.caption).foregroundStyle(.orange)
                    }
                }
                section("Slideshow & Export") { ExportSettings(photos: photos, slideCount: slides.count, playing: $playing) }
            }
            .padding(12)
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func section<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            content()
        }
    }
}

/// Shape, size and target spot of the slides, with a live preview on the object's own photo.
private struct SlideSettings: View {
    @State private var align = AlignModel.shared
    static let sizes = [1080, 1440, 1920, 2560, 3840]

    var body: some View {
        let s = align.session ?? AlignSession(folder: "")
        let ratio = s.settings.aspect.ratio(photoAspect: s.referenceAspect)
        VStack(alignment: .leading, spacing: 10) {
            Picker("Shape", selection: binding(\.settings.aspect)) {
                ForEach(AlignAspect.allCases) { Text($0.title).tag($0) }
            }
            switch s.settings.sizeMode {
            case .frameFraction:
                // Older sessions are switched when opened; just in case.
                Button("Keep the Ball the Same Size") { align.update { $0.useSameObjectSize() } }
            case .objectMultiple(let k):
                HStack {
                    Text("Ball").frame(width: 48, alignment: .leading)
                    // The object's width as a share of the slide's width: 1 / k.
                    Slider(value: Binding(get: { 1 / k }, set: { v in align.update { $0.settings.sizeMode = .objectMultiple(1 / v) } }),
                           in: 0.025...0.5)
                    Text("\(Int((100 / k).rounded())) %").monospacedDigit().frame(width: 44, alignment: .trailing)
                }
                .font(.callout)
                .help("How big the ball is in every slide (its width as a share of the slide's width). It is exactly this size, at exactly the spot, in every slide.")
                Picker("Max zoom", selection: binding(\.settings.maxUpscale)) {
                    Text("1× (sharpest)").tag(1.0)
                    Text("1.5×").tag(1.5)
                    Text("2×").tag(2.0)
                    Text("3×").tag(3.0)
                    Text("No limit").tag(0.0)
                }
                .help("When the object was far away, its photo must be enlarged to show it at this size. Photos that need more than this are skipped as \"Too far away\" (they would look soft).")
            }
            Text("Spot: where the object goes (drag or click in the frame)").font(.callout).foregroundStyle(.secondary)
            AnchorEditor(anchor: binding(\.settings.anchor), ratio: ratio)
                .frame(height: ratio < 1 ? 190 : 150)
            HStack(spacing: 4) {
                ForEach(Array(AnchorEditor.presets.enumerated()), id: \.offset) { _, p in
                    let on = abs(s.settings.anchor.x - p.1.x) < 0.005 && abs(s.settings.anchor.y - p.1.y) < 0.005
                    Button(p.0) { setAnchor(p.1) }
                        .buttonStyle(.bordered).tint(on ? .accentColor : nil)
                        .help(p.2)
                }
            }
            .controlSize(.small)
            spotSlider("Across", value: s.settings.anchor.x) { v in setAnchor(CGPoint(x: v, y: s.settings.anchor.y)) }
            spotSlider("Down", value: s.settings.anchor.y) { v in setAnchor(CGPoint(x: s.settings.anchor.x, y: v)) }
            Picker("Output", selection: binding(\.settings.outputLongEdge)) {
                ForEach(Self.sizes, id: \.self) { n in
                    let sz = AlignSettings.sizeLabel(n, ratio: ratio)
                    Text(sz).tag(n)
                }
            }
            if let ref = s.references.first {
                Text("Preview").font(.callout).foregroundStyle(.secondary)
                let r = AlignCrop.rect(objectBox: ref.box, photoAspect: s.referenceAspect,
                                       referenceAspect: s.referenceAspect, settings: s.settings)
                if let crop = r.rect {
                    SlideImage(url: ref.url, crop: crop, ratio: ratio, maxPixel: 1600, spot: s.settings.anchor)
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                } else {
                    Text("In this photo the object is too close to the edge for this spot and size.")
                        .font(.caption).foregroundStyle(.orange)
                }
            }
        }
    }

    private func binding<T>(_ path: WritableKeyPath<AlignSession, T>) -> Binding<T> {
        Binding(get: { (align.session ?? AlignSession(folder: ""))[keyPath: path] },
                set: { v in align.update { $0[keyPath: path] = v } })
    }

    private func setAnchor(_ p: CGPoint) {
        align.update { $0.settings.anchor = CGPoint(x: min(max(p.x, 0), 1), y: min(max(p.y, 0), 1)) }
    }

    /// Exact position of the spot, 0 % (left / top) … 100 % (right / bottom) of the slide.
    private func spotSlider(_ title: String, value: Double, set: @escaping (Double) -> Void) -> some View {
        HStack {
            Text(title).frame(width: 48, alignment: .leading)
            Slider(value: Binding(get: { value }, set: set), in: 0...1)
            Text("\(Int((value * 100).rounded())) %").monospacedDigit().frame(width: 44, alignment: .trailing)
        }
        .font(.callout)
    }
}

extension AlignSettings {
    static func sizeLabel(_ long: Int, ratio: Double) -> String {
        var s = AlignSettings(); s.outputLongEdge = long; s.aspect = .original
        let o = s.outputSize(photoAspect: ratio)
        return "\(o.width) × \(o.height)"
    }
}

private struct ExportSettings: View {
    let photos: [ShotPhoto]
    let slideCount: Int
    @Binding var playing: Bool
    @Environment(AppModel.self) private var model
    @State private var align = AlignModel.shared

    var body: some View {
        let s = align.session ?? AlignSession(folder: "")
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Per slide")
                Slider(value: binding(\.secondsPerSlide), in: 0.3...5)
                Text(String(format: "%.1f s", s.secondsPerSlide)).monospacedDigit().frame(width: 44, alignment: .trailing)
            }
            HStack {
                Text("Crossfade")
                Slider(value: binding(\.crossfade), in: 0...1)
                Text(String(format: "%.1f s", s.crossfade)).monospacedDigit().frame(width: 44, alignment: .trailing)
            }
            Button {
                playing = true
            } label: { Label("Play \(slideCount) Slides", systemImage: "play.fill").frame(maxWidth: .infinity) }
                .disabled(slideCount == 0)
                .keyboardShortcut("p", modifiers: [])
            Toggle("Numbered JPG files", isOn: binding(\.exportJPEG))
            Toggle("Slideshow video (MP4)", isOn: binding(\.exportMovie))
            Toggle("Apply my edits", isOn: binding(\.applyEdits))
                .help("Use the look of photos you edited in Auto Edit (their own crop and rotation are ignored)")
            if align.isExporting {
                ProgressView(value: Double(align.exportDone), total: Double(max(align.exportTotal, 1)))
                HStack {
                    Text("Rendering… \(align.exportDone) / \(align.exportTotal)").monospacedDigit()
                    Spacer()
                    Button("Stop") { align.cancelExport() }
                }
                .font(.callout)
            } else {
                Button {
                    export()
                } label: { Label("Export \(slideCount) Slides…", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent)
                    .disabled(slideCount == 0 || (!s.exportJPEG && !s.exportMovie))
            }
        }
    }

    private func export() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true
        p.prompt = "Export Here"
        p.message = "Choose a folder for the \(slideCount) aligned slides"
        guard p.runModal() == .OK, let dest = p.url else { return }
        align.export(photos, to: dest, parallel: max(1, min(3, model.parallelReads)))
    }

    private func binding<T>(_ path: WritableKeyPath<AlignSession, T>) -> Binding<T> {
        Binding(get: { (align.session ?? AlignSession(folder: ""))[keyPath: path] },
                set: { v in align.update { $0[keyPath: path] = v } })
    }
}

/// A frame of the slide's shape with a draggable dot: where the object goes.
struct AnchorEditor: View {
    @Binding var anchor: CGPoint
    let ratio: Double
    static let presets: [(String, CGPoint, String)] = [
        ("Centre", CGPoint(x: 0.5, y: 0.5), "Middle of the slide"),
        ("↖", CGPoint(x: 1.0 / 3, y: 1.0 / 3), "Upper-left third"), ("↗", CGPoint(x: 2.0 / 3, y: 1.0 / 3), "Upper-right third"),
        ("↙", CGPoint(x: 1.0 / 3, y: 2.0 / 3), "Lower-left third"), ("↘", CGPoint(x: 2.0 / 3, y: 2.0 / 3), "Lower-right third"),
    ]

    var body: some View {
        GeometryReader { geo in
            let r = CropOverlay.fitRect(CGSize(width: ratio, height: 1), in: geo.size)
            ZStack(alignment: .topLeading) {
                Path { p in
                    p.addRect(r)
                    for k in 1...2 {
                        let x = r.minX + r.width * CGFloat(k) / 3, y = r.minY + r.height * CGFloat(k) / 3
                        p.move(to: CGPoint(x: x, y: r.minY)); p.addLine(to: CGPoint(x: x, y: r.maxY))
                        p.move(to: CGPoint(x: r.minX, y: y)); p.addLine(to: CGPoint(x: r.maxX, y: y))
                    }
                }
                .stroke(Color.secondary.opacity(0.6), lineWidth: 1)
                Circle().fill(Color.accentColor).frame(width: 14, height: 14)
                    .overlay(Circle().stroke(.white, lineWidth: 2))
                    .position(x: r.minX + anchor.x * r.width, y: r.minY + anchor.y * r.height)
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            .contentShape(Rectangle())
            // Measured in this frame's own space, so the dot lands where the pointer is.
            .highPriorityGesture(DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.space)).onChanged { v in
                anchor = CGPoint(x: min(max((v.location.x - r.minX) / max(r.width, 1), 0), 1),
                                 y: min(max((v.location.y - r.minY) / max(r.height, 1), 0), 1))
            })
        }
        .coordinateSpace(name: Self.space)
    }
    private static let space = "AnchorEditor"
}

// MARK: - Images

/// `crop` of the photo (normalised, top-left origin) filling a frame of shape `ratio`.
struct SlideImage: View {
    let url: URL
    let crop: CGRect
    let ratio: Double
    var maxPixel = 1200
    /// Draws a small cross where the object should be.
    var spot: CGPoint?
    @State private var image: NSImage?

    init(url: URL, crop: CGRect, ratio: Double, maxPixel: Int = 1200, spot: CGPoint? = nil) {
        self.url = url; self.crop = crop; self.ratio = ratio; self.maxPixel = maxPixel; self.spot = spot
        _image = State(initialValue: ThumbnailCache.shared.cached(for: url, maxPixel: maxPixel))
    }

    var body: some View {
        Color.black
            .aspectRatio(ratio, contentMode: .fit)
            .overlay {
                GeometryReader { g in
                    if let image {
                        let iw = g.size.width / max(crop.width, 0.001), ih = g.size.height / max(crop.height, 0.001)
                        Image(nsImage: image).resizable().interpolation(.high)
                            .frame(width: iw, height: ih)
                            .offset(x: -crop.minX * iw, y: -crop.minY * ih)
                    } else {
                        ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    if let spot {
                        Path { p in
                            let c = CGPoint(x: spot.x * g.size.width, y: spot.y * g.size.height)
                            p.move(to: CGPoint(x: c.x - 9, y: c.y)); p.addLine(to: CGPoint(x: c.x + 9, y: c.y))
                            p.move(to: CGPoint(x: c.x, y: c.y - 9)); p.addLine(to: CGPoint(x: c.x, y: c.y + 9))
                        }
                        .stroke(Color.red, lineWidth: 1.5)
                        .shadow(color: .black, radius: 1)
                    }
                }
            }
            .clipped()
            .task(id: "\(url.path)#\(maxPixel)") {
                // Always the current photo: this view is reused when stepping through photos.
                if let c = ThumbnailCache.shared.cached(for: url, maxPixel: maxPixel) { image = c; return }
                image = nil
                image = await ThumbnailCache.shared.image(for: url, maxPixel: maxPixel)
            }
    }
}

/// Close-up of the object in its photo.
private struct ObjectThumb: View {
    let url: URL
    let box: CGRect
    var body: some View {
        SlideImageSquare(url: url, box: box)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .help(url.lastPathComponent)
    }
}

/// Square close-up around a box, shown with the photo's own proportions.
private struct SlideImageSquare: View {
    let url: URL
    let box: CGRect
    @State private var image: NSImage?
    var body: some View {
        GeometryReader { g in
            if let image, image.size.height > 0 {
                let a = image.size.width / image.size.height
                // Square of twice the box's long side (in pixels), in normalised units per axis.
                let side = max(box.width * a, box.height) * 2.2
                let cw = side / a, ch = side
                let iw = g.size.width / cw, ih = g.size.height / ch
                Image(nsImage: image).resizable()
                    .frame(width: iw, height: ih)
                    .offset(x: -(box.midX - cw / 2) * iw, y: -(box.midY - ch / 2) * ih)
            }
        }
        .background(Color.black)
        .clipped()
        .task(id: url) { image = await ThumbnailCache.shared.image(for: url, maxPixel: 1600) }
    }
}

private struct AlignCard: View {
    let url: URL
    let status: AlignSession.Status
    let crop: CGRect?
    let session: AlignSession?
    let onOpen: () -> Void
    @State private var align = AlignModel.shared

    var body: some View {
        let st = session?.photos[url.path]
        let ratio = session.map { $0.settings.aspect.ratio(photoAspect: $0.referenceAspect) } ?? 16.0 / 9
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .topLeading) {
                Group {
                    if let crop {
                        SlideImage(url: url, crop: crop, ratio: ratio, maxPixel: 1200)
                    } else {
                        ThumbnailView(url: url, maxPixel: 480)
                            .overlay {
                                if let box = st?.box { BoxOutline(box: box, aspect: st?.aspect ?? 1.5, color: .orange) }
                            }
                    }
                }
                .frame(maxWidth: .infinity).frame(height: 140)
                .background(.black.opacity(0.85))
                .clipShape(RoundedRectangle(cornerRadius: 6))
                badge.padding(6)
            }
            .contentShape(Rectangle())
            .onTapGesture(perform: onOpen)
            HStack(spacing: 6) {
                Text(url.lastPathComponent).font(.callout).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 2)
                if st?.manual != nil { Image(systemName: "hand.point.up.left.fill").foregroundStyle(.secondary).help("Set by hand") }
                if let c = st?.detection?.confidence, st?.manual == nil {
                    Text("\(Int((c * 100).rounded())) %").font(.caption).monospacedDigit().foregroundStyle(.secondary)
                        .help("How sure the finder is")
                }
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))
        .contextMenu {
            Button("Check / Fix…", action: onOpen)
            if st?.detection != nil, st?.manual == nil { Button("Looks Right") { align.confirm(url) } }
            if st?.manual != nil { Button("Clear My Fix") { align.clearFix(url) } }
            if status == .tooCloseToEdge || status == .tooSmall || st?.includeAnyway == true {
                Toggle(status == .tooSmall ? "Include Anyway (Soft)" : "Include Anyway (Object Off the Spot)", isOn: Binding(get: { st?.includeAnyway ?? false },
                                                                         set: { align.setIncludeAnyway(url, $0) }))
            }
            Divider()
            Button(status == .excluded ? "Include" : "Exclude") { align.setExcluded([url], status != .excluded) }
            Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        }
    }

    @ViewBuilder private var badge: some View {
        let (icon, color, help): (String, Color, String) = switch status {
        case .ready: ("checkmark.circle.fill", .green, "Ready")
        case .unsure: ("questionmark.circle.fill", .orange, "Not sure: check it")
        case .tooCloseToEdge: ("exclamationmark.triangle.fill", .yellow, "Too close to the edge: skipped")
        case .tooSmall: ("arrow.up.left.and.arrow.down.right.circle.fill", .purple, "Too far away: the slide would need too much zoom and look soft, so it is skipped")
        case .notFound: ("xmark.circle.fill", .red, "Object not found")
        case .excluded: ("minus.circle.fill", .gray, "Excluded")
        case .pending: ("circle.dashed", .secondary, "Not looked at yet")
        }
        Image(systemName: icon).font(.title2).symbolRenderingMode(.palette)
            .foregroundStyle(.white, color)
            .shadow(radius: 1)
            .help(help)
    }
}

/// Outline of a normalised box over an image of the given aspect shown with `.fit`.
private struct BoxOutline: View {
    let box: CGRect
    let aspect: Double
    var color: Color = .yellow
    var body: some View {
        GeometryReader { g in
            let fit = CropOverlay.fitRect(CGSize(width: aspect, height: 1), in: g.size)
            let pad: CGFloat = 4
            RoundedRectangle(cornerRadius: 3)
                .strokeBorder(color, lineWidth: 2)
                .shadow(color: .black.opacity(0.8), radius: 1)
                .frame(width: box.width * fit.width + 2 * pad, height: box.height * fit.height + 2 * pad)
                .position(x: fit.minX + box.midX * fit.width, y: fit.minY + box.midY * fit.height)
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Boxing the object / fixing a photo

/// Large photo where the object is boxed: to choose it, or to check and fix one photo after another.
private struct ObjectBoxSheet: View {
    let kind: AlignView.SheetState.Kind
    let urls: [URL]
    @State var current: URL
    let onClose: () -> Void
    @State private var align = AlignModel.shared
    @State private var image: NSImage?
    /// Box being drawn or chosen (normalised, top-left origin).
    @State private var draft: CGRect?
    @State private var dragMode: DragMode?
    @State private var zoom: CGFloat = 1
    @State private var focus = CGPoint(x: 0.5, y: 0.5)
    /// The photo as the finder sees it, for fitting the selection to the ball's edge.
    @State private var workImage: CGImage?
    @AppStorage("alignSnapToEdge") private var snapToEdge = true
    @State private var snapNote: String?

    enum DragMode { case draw, move(CGRect), resize(fixed: CGPoint) }
    private static let unit = CGRect(x: 0, y: 0, width: 1, height: 1)

    init(kind: AlignView.SheetState.Kind, urls: [URL], current: URL, onClose: @escaping () -> Void) {
        self.kind = kind; self.urls = urls; self.onClose = onClose
        _current = State(initialValue: current)
    }

    private var index: Int? { urls.firstIndex(of: current) }
    private var state: AlignPhotoState? { align.session?.photos[current.path] }
    /// What is shown: the box being drawn, else the photo's box.
    private var shownBox: CGRect? { draft ?? (kind == .fix ? state?.box : nil) }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                canvas
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.black)
                if kind == .fix { fixPanel.frame(width: 280) }
            }
            Divider()
            bottomBar.padding(12)
        }
        .frame(minWidth: 1000, idealWidth: 1300, minHeight: 650, idealHeight: 860)
        .task(id: current) {
            image = nil; draft = nil; workImage = nil; snapNote = nil
            if let b = state?.box ?? align.session?.references.first?.box, kind == .fix { focus = CGPoint(x: b.midX, y: b.midY) }
            image = await ThumbnailCache.shared.image(for: current, maxPixel: 2400)
            let url = current
            let work = await Task.detached(priority: .userInitiated) {
                ImageLoader.thumbnail(url: url, maxPixel: ObjectFinder.workPixel)
            }.value
            if current == url { workImage = work }
        }
        .onChange(of: zoom) { _, _ in
            if let b = draft ?? shownBox { focus = CGPoint(x: b.midX, y: b.midY) }
        }
    }

    // Photo with zoom. Drag to select the object (a circle that snaps to a ball's edge), click to
    // select around a point, drag inside the selection to move it and its corners to resize it.
    private var canvas: some View {
        GeometryReader { geo in
            if let image {
                let disp = displayRect(image.size, in: geo.size)
                ZStack(alignment: .topLeading) {
                    Image(nsImage: image).resizable().interpolation(.high)
                        .frame(width: disp.width, height: disp.height)
                        .offset(x: disp.minX, y: disp.minY)
                    if let b = shownBox {
                        let r = viewRect(b, disp)
                        let manual = draft != nil || state?.manual != nil
                        let color: Color = manual ? .green : .yellow
                        Rectangle().stroke(color.opacity(0.7), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                            .frame(width: max(r.width, 4), height: max(r.height, 4))
                            .position(x: r.midX, y: r.midY)
                        Ellipse().stroke(color, lineWidth: 2)
                            .shadow(color: .black, radius: 1)
                            .frame(width: max(r.width, 4), height: max(r.height, 4))
                            .position(x: r.midX, y: r.midY)
                        // Centre mark: what is put on the spot.
                        Path { p in
                            p.move(to: CGPoint(x: r.midX - 5, y: r.midY)); p.addLine(to: CGPoint(x: r.midX + 5, y: r.midY))
                            p.move(to: CGPoint(x: r.midX, y: r.midY - 5)); p.addLine(to: CGPoint(x: r.midX, y: r.midY + 5))
                        }
                        .stroke(color, lineWidth: 1)
                        ForEach(0..<4, id: \.self) { k in
                            let c = corner(r, k)
                            Rectangle().fill(.white).frame(width: 8, height: 8)
                                .overlay(Rectangle().stroke(.black.opacity(0.6), lineWidth: 1))
                                .position(c)
                        }
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
                .clipped()
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { v in
                        if dragMode == nil { dragMode = mode(at: v.startLocation, disp) }
                        guard hypot(v.translation.width, v.translation.height) > 3 else { return }
                        let p = normalised(v.location, disp)
                        switch dragMode {
                        case .move(let o):
                            let dx = v.translation.width / disp.width, dy = v.translation.height / disp.height
                            draft = CGRect(x: min(max(o.minX + dx, 0), 1 - o.width), y: min(max(o.minY + dy, 0), 1 - o.height),
                                           width: o.width, height: o.height)
                        case .resize(let f):
                            draft = CGRect(x: min(f.x, p.x), y: min(f.y, p.y), width: abs(p.x - f.x), height: abs(p.y - f.y))
                        default:
                            let st = normalised(v.startLocation, disp)
                            draft = CGRect(x: min(st.x, p.x), y: min(st.y, p.y), width: abs(p.x - st.x), height: abs(p.y - st.y))
                        }
                        snapNote = nil
                    }
                    .onEnded { v in
                        let m = dragMode
                        dragMode = nil
                        if hypot(v.translation.width, v.translation.height) <= 3 {
                            // Click: a selection of the usual size around that point, fitted to the edge.
                            let p = normalised(v.location, disp)
                            let a = image.size.width / max(image.size.height, 1)
                            let size = defaultBoxSize(aspect: a)
                            finish(CGRect(x: p.x - size.width / 2, y: p.y - size.height / 2, width: size.width, height: size.height),
                                   snap: true, range: 0.35...2.2)
                            return
                        }
                        guard let d = draft else { return }
                        switch m {
                        case .move, .resize: finish(d, snap: false)   // fine adjustment: keep it exactly
                        default: finish(d, snap: true)
                        }
                    })
                .overlay(alignment: .topLeading) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(kind == .object
                             ? "Drag around the ball, or click its middle. Then drag the circle or its corners to adjust; zoom in for precision."
                             : "Drag around the object or click its middle; drag the circle or its corners to adjust.")
                        if kind == .object {
                            Text("Tip: choose a ball in play at a typical size, not one held close to the camera.")
                                .foregroundStyle(.white.opacity(0.75))
                        }
                        if let snapNote { Text(snapNote).foregroundStyle(.green) }
                    }
                    .font(.callout).padding(6)
                    .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 6))
                    .foregroundStyle(.white).padding(8)
                    .allowsHitTesting(false)
                }
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func viewRect(_ b: CGRect, _ disp: CGRect) -> CGRect {
        CGRect(x: disp.minX + b.minX * disp.width, y: disp.minY + b.minY * disp.height,
               width: b.width * disp.width, height: b.height * disp.height)
    }

    /// Corner `k` (0 top-left, 1 top-right, 2 bottom-right, 3 bottom-left).
    private func corner(_ r: CGRect, _ k: Int) -> CGPoint {
        [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)][k]
    }

    /// What a drag starting at `start` does: resize from a corner, move the selection, or draw anew.
    private func mode(at start: CGPoint, _ disp: CGRect) -> DragMode {
        guard let b = shownBox else { return .draw }
        let r = viewRect(b, disp)
        for k in 0..<4 where hypot(corner(r, k).x - start.x, corner(r, k).y - start.y) <= 10 {
            let o = corner(b, (k + 2) % 4)
            return .resize(fixed: o)
        }
        return r.insetBy(dx: -3, dy: -3).contains(start) ? .move(b) : .draw
    }

    /// Ends a selection: fits it to the object's round edge (if asked and found), then keeps it
    /// (choosing the object) or saves it as this photo's fix.
    private func finish(_ box: CGRect, snap: Bool, range: ClosedRange<Double> = 0.6...1.8) {
        let b = box.intersection(Self.unit)
        guard !b.isNull, b.width > 0.002, b.height > 0.002 else { return }
        draft = b
        guard snap, snapToEdge, let img = workImage else { commit(b); return }
        let url = current
        Task {
            let fit = await Task.detached(priority: .userInitiated) { RoundFit.fit(img, near: b, sizeRange: range) }.value
            guard current == url, draft == b, dragMode == nil else { return }   // changed meanwhile
            if let fit, fit.score >= RoundFit.acceptScore, !fit.box.intersection(Self.unit).isNull {
                snapNote = "Fitted to the ball's edge. Drag the corners if it isn't right."
                commit(fit.box.intersection(Self.unit))
            } else {
                snapNote = "No round edge found here: kept your selection."
                commit(b)
            }
        }
    }

    private func commit(_ b: CGRect) {
        if kind == .fix { align.setManual(current, box: b); draft = nil } else { draft = b }
    }

    /// Where the photo is drawn: fitted, then zoomed around `focus` (kept inside the view).
    private func displayRect(_ size: CGSize, in view: CGSize) -> CGRect {
        let fit = CropOverlay.fitRect(size, in: view)
        let w = fit.width * zoom, h = fit.height * zoom
        func place(_ len: CGFloat, _ viewLen: CGFloat, _ f: CGFloat, _ fitMin: CGFloat) -> CGFloat {
            guard len > viewLen else { return zoom == 1 ? fitMin : (viewLen - len) / 2 }
            return min(0, max(viewLen - len, viewLen / 2 - f * len))
        }
        return CGRect(x: place(w, view.width, focus.x, fit.minX), y: place(h, view.height, focus.y, fit.minY), width: w, height: h)
    }

    private func normalised(_ p: CGPoint, _ disp: CGRect) -> CGPoint {
        CGPoint(x: min(max((p.x - disp.minX) / disp.width, 0), 1), y: min(max((p.y - disp.minY) / disp.height, 0), 1))
    }

    /// Size of a selection placed by a click: this photo's box, else the latest fix (balls in play
    /// are about that size), else the object's, else 3 % of the long edge.
    private func defaultBoxSize(aspect a: Double) -> CGSize {
        if let b = draft ?? state?.box ?? align.session?.references.last?.box { return b.size }
        return CGSize(width: a >= 1 ? 0.03 : 0.03 * a, height: a >= 1 ? 0.03 * a : 0.03)
    }

    // Result of this photo and what to do with it.
    private var fixPanel: some View {
        let s = align.session ?? AlignSession(folder: "")
        let (status, crop) = s.status(current.path)
        let ratio = s.settings.aspect.ratio(photoAspect: s.referenceAspect)
        return VStack(alignment: .leading, spacing: 10) {
            Text("Slide").font(.headline)
            if let crop {
                SlideImage(url: current, crop: crop, ratio: ratio, maxPixel: 2400, spot: s.settings.anchor)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
            }
            Group {
                switch status {
                case .ready: Label(state?.manual != nil ? "Set by hand" : "Found", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                case .unsure: Label("Not sure: is the box on the object?", systemImage: "questionmark.circle.fill").foregroundStyle(.orange)
                case .tooSmall: Label("Too far away: to show the object at the same size this photo would be enlarged too much (it would look soft), so it is skipped.",
                                      systemImage: "arrow.up.left.and.arrow.down.right.circle.fill").foregroundStyle(.purple)
                case .tooCloseToEdge: Label("Too close to the edge: no crop can put it on the spot, so this photo is skipped.",
                                            systemImage: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
                case .notFound: Label("Not found. Box it by hand, or exclude the photo.", systemImage: "xmark.circle.fill").foregroundStyle(.red)
                case .excluded: Label("Excluded", systemImage: "minus.circle.fill").foregroundStyle(.secondary)
                case .pending: Label("Not looked at yet", systemImage: "circle.dashed").foregroundStyle(.secondary)
                }
            }
            .font(.callout)
            if status == .unsure || (status == .ready && state?.manual == nil && state?.detection != nil) {
                Button { align.confirm(current); step(1) } label: { Label("Looks Right", systemImage: "checkmark").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.return, modifiers: [])
                    .help("Confirms the box (↩) and goes to the next photo. Confirmed photos also help find the object in others.")
            }
            if status == .tooCloseToEdge || status == .tooSmall || state?.includeAnyway == true {
                Toggle(status == .tooSmall ? "Include anyway (soft)" : "Include anyway (object off the spot)", isOn: Binding(
                    get: { state?.includeAnyway ?? false }, set: { align.setIncludeAnyway(current, $0) }))
            }
            if state?.manual != nil, align.session?.references.first?.path != current.path {
                Button("Clear My Fix") { align.clearFix(current) }
            }
            Button(status == .excluded ? "Include This Photo" : "Exclude This Photo") {
                align.setExcluded([current], status != .excluded)
                if status != .excluded { step(1) }
            }
            .keyboardShortcut(.delete, modifiers: [])
            Spacer()
            Text("Zoom").font(.callout).foregroundStyle(.secondary)
            Picker("Zoom", selection: $zoom) {
                Text("1×").tag(CGFloat(1)); Text("2×").tag(CGFloat(2)); Text("4×").tag(CGFloat(4)); Text("8×").tag(CGFloat(8))
            }
            .pickerStyle(.segmented).labelsHidden()
            Text("Zoom centres on the object.").font(.caption).foregroundStyle(.secondary)
        }
        .padding(12)
    }

    private var bottomBar: some View {
        HStack {
            if kind == .fix {
                Button { step(-1) } label: { Image(systemName: "chevron.left") }
                    .keyboardShortcut(.leftArrow, modifiers: []).disabled((index ?? 0) <= 0)
                Button { step(1) } label: { Image(systemName: "chevron.right") }
                    .keyboardShortcut(.rightArrow, modifiers: []).disabled((index ?? urls.count) >= urls.count - 1)
            } else {
                Picker("Zoom", selection: $zoom) {
                    Text("1×").tag(CGFloat(1)); Text("2×").tag(CGFloat(2)); Text("4×").tag(CGFloat(4)); Text("8×").tag(CGFloat(8))
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 180)
                .help("Zooms in on the selection")
            }
            Toggle("Snap to edge", isOn: $snapToEdge)
                .help("Fits the selection to the round edge of a ball when you draw it or click it")
            Text(current.lastPathComponent).font(.headline).lineLimit(1).truncationMode(.middle)
            if let index { Text("\(index + 1) of \(urls.count)").foregroundStyle(.secondary).fixedSize() }
            Spacer()
            if kind == .object {
                Button("Cancel") { onClose() }.keyboardShortcut(.cancelAction)
                Button("Follow This Object") {
                    if let d = draft { align.setObject(url: current, box: d.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))) }
                    onClose()
                }
                .keyboardShortcut(.defaultAction)
                .disabled((draft?.width ?? 0) < 0.002)
            } else {
                Button("Done") { onClose() }.keyboardShortcut(.cancelAction)
            }
        }
    }

    private func step(_ d: Int) {
        guard let index, urls.indices.contains(index + d) else { return }
        current = urls[index + d]
    }
}

// MARK: - Slideshow

/// Plays the aligned slides: Space pauses, ← / → step, Esc closes.
private struct SlideshowSheet: View {
    let slides: [(url: URL, crop: CGRect)]
    let session: AlignSession
    @Environment(\.dismiss) private var dismiss
    @State private var index = 0
    @State private var playing = true
    @State private var showSpot = false

    var body: some View {
        let ratio = session.settings.aspect.ratio(photoAspect: session.referenceAspect)
        VStack(spacing: 0) {
            ZStack {
                Color.black
                if slides.indices.contains(index) {
                    SlideImage(url: slides[index].url, crop: slides[index].crop, ratio: ratio, maxPixel: 2400,
                               spot: showSpot ? session.settings.anchor : nil)
                        .id(index)
                        .transition(.opacity)
                }
            }
            .animation(.easeInOut(duration: session.crossfade), value: index)
            HStack {
                Button { step(-1) } label: { Image(systemName: "backward.fill") }.keyboardShortcut(.leftArrow, modifiers: [])
                Button { playing.toggle() } label: { Image(systemName: playing ? "pause.fill" : "play.fill").frame(width: 18) }
                    .keyboardShortcut(.space, modifiers: [])
                Button { step(1) } label: { Image(systemName: "forward.fill") }.keyboardShortcut(.rightArrow, modifiers: [])
                Text(slides.isEmpty ? "No slides" : "\(index + 1) of \(slides.count)").monospacedDigit().foregroundStyle(.secondary)
                if slides.indices.contains(index) {
                    Text(slides[index].url.lastPathComponent).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                }
                Spacer()
                Toggle("Show the spot", isOn: $showSpot).toggleStyle(.checkbox)
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding(10)
        }
        .frame(minWidth: 900, idealWidth: 1400, minHeight: 600, idealHeight: 900)
        .task(id: playing) {
            while playing && !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(max(0.3, session.secondsPerSlide) * 1_000_000_000))
                guard playing, !Task.isCancelled, !slides.isEmpty else { break }
                index = (index + 1) % slides.count
                // Warm the next one so it appears without a spinner.
                let next = slides[(index + 1) % slides.count].url
                Task { _ = await ThumbnailCache.shared.image(for: next, maxPixel: 2400) }
            }
        }
    }

    private func step(_ d: Int) {
        guard !slides.isEmpty else { return }
        index = (index + d + slides.count) % slides.count
    }
}
