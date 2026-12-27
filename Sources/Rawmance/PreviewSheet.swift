import SwiftUI
import AppKit
import RawmanceCore

/// Large preview of the photos currently shown in Review, with interactive zoom (1×–4×), pan,
/// optional Focus Peaking heatmap, Photo Info popover (I), and full keyboard triage:
/// ← / → previous / next,  K / P keep/pick,  X reject,  U unflag,  D (or ⌘⌫) delete,  E auto-edit,  Esc close.
struct PreviewSheet: View {
    @State var currentURL: URL
    @Binding var previewURL: URL?
    @Environment(AppModel.self) private var model
    @Environment(EditModel.self) private var editor

    @State private var zoom: CGFloat = 1.0
    @State private var pan: CGSize = .zero
    @State private var dragStart: CGSize = .zero
    @State private var showPeaking = false
    @State private var peakingImage: CGImage?
    @State private var showEdited = true
    @State private var showInfo = false

    var body: some View {
        let list = model.filtered
        let index = list.firstIndex { $0.url == currentURL }
        let item = index.map { list[$0] } ?? model.results.first { $0.url == currentURL }
        let editedURL = editor.editedURL(for: currentURL)
        let displayURL = (showEdited && editedURL != nil) ? editedURL! : currentURL

        VStack(spacing: 0) {
            GeometryReader { geo in
                ZStack {
                    ThumbnailView(url: displayURL, maxPixel: 2400)
                        .overlay {
                            if showPeaking, let peakingImage {
                                Image(decorative: peakingImage, scale: 1)
                                    .resizable()
                                    .scaledToFit()
                                    .allowsHitTesting(false)
                            }
                        }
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
                                if zoom > 1 {
                                    zoom = 1; pan = .zero; dragStart = .zero
                                } else {
                                    zoom = 2.5
                                }
                            }
                        }
                }
                .background(.black)
                .clipped()
                .overlay(alignment: .topLeading) {
                    HStack(spacing: 8) {
                        ForEach([1.0, 2.0, 4.0], id: \.self) { z in
                            Button("\(Int(z))×") {
                                withAnimation(.easeInOut(duration: 0.15)) {
                                    zoom = z
                                    if z == 1 { pan = .zero; dragStart = .zero }
                                }
                            }
                            .buttonStyle(.bordered)
                            .tint(abs(zoom - z) < 0.1 ? .accentColor : .white)
                        }
                        Toggle("Focus Peaking", isOn: $showPeaking)
                            .toggleStyle(.button)
                            .help("Highlight sharp in-focus edges in cyan/green")
                        if editedURL != nil {
                            Toggle(showEdited ? "Showing Edited" : "Showing Original", isOn: $showEdited)
                                .toggleStyle(.button)
                        }
                    }
                    .controlSize(.small)
                    .padding(10)
                    .background(.black.opacity(0.55), in: Capsule())
                    .padding(10)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 10) {
                    Button { move(-1, in: list, from: index) } label: { Image(systemName: "chevron.left") }
                        .keyboardShortcut(.leftArrow, modifiers: [])
                        .disabled((index ?? 0) <= 0)
                    Button { move(1, in: list, from: index) } label: { Image(systemName: "chevron.right") }
                        .keyboardShortcut(.rightArrow, modifiers: [])
                        .disabled(index == nil || index! >= list.count - 1)

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(currentURL.lastPathComponent).font(.headline)
                            if let cl = model.colorLabels[currentURL] {
                                Circle().fill(colorForLabel(cl)).frame(width: 10, height: 10)
                            }
                        }
                        Text(currentURL.deletingLastPathComponent().path)
                            .font(.caption).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle)
                    }
                    Spacer()
                    if let index { Text("\(index + 1) / \(list.count)").monospacedDigit().foregroundStyle(.secondary) }
                    if let item {
                        StatusChip(status: model.status(item))
                        Menu {
                            ForEach(1...10, id: \.self) { r in
                                Button("Rate \(r)/10") { model.setManualRating(r, for: [item]) }
                            }
                            if model.manualRatings[item.url] != nil {
                                Divider()
                                Button("Reset to Automatic Rating") { model.setManualRating(nil, for: [item]) }
                            }
                        } label: {
                            RatingBadge(rating: model.rating(item))
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                    }
                    Button { showInfo.toggle() } label: { Image(systemName: "info.circle") }
                        .keyboardShortcut("i", modifiers: [])
                        .help("Photo Info & EXIF (I)")
                        .popover(isPresented: $showInfo) {
                            PhotoInfoPopover(url: currentURL, item: item, analysis: editor.analysis(for: currentURL))
                        }
                    Button("Reveal in Finder") { if let item { model.revealInFinder(item) } }
                    Button {
                        if let item {
                            model.addToEdit([item.url])
                            editor.autoEdit([item.url], root: model.folder, overrides: editor.overrides(for: [item.url]))
                            model.editFocus = item.url
                            previewURL = nil
                            model.mode = .edit
                        }
                    } label: { Label("Auto Edit", systemImage: "wand.and.stars") }
                        .keyboardShortcut("e", modifiers: [])
                        .disabled(editor.isRunning)
                    Button { if let item { advanceAfter { model.keep([item]) } } } label: { Label("Keep", systemImage: "checkmark") }
                        .keyboardShortcut("k", modifiers: [])
                        .help("It's fine – move it to Good (K or P)")
                    Button(role: .destructive) {
                        if let item { advanceAfter { model.delete([item]) } }
                    } label: { Label("Delete", systemImage: "trash") }
                        .tint(.red)
                        .keyboardShortcut("d", modifiers: [])
                        .help("Delete (D or ⌘⌫) — 5 seconds to undo")
                        .background {
                            Group {
                                Button("") { if let item { advanceAfter { model.delete([item]) } } }
                                    .keyboardShortcut(.delete, modifiers: .command)
                                Button("") { if let item { advanceAfter { model.setFlag(.pick, for: [item]) } } }
                                    .keyboardShortcut("p", modifiers: [])
                                Button("") { if let item { advanceAfter { model.setFlag(.reject, for: [item]) } } }
                                    .keyboardShortcut("x", modifiers: [])
                                Button("") { if let item { model.setFlag(nil, for: [item]) } }
                                    .keyboardShortcut("u", modifiers: [])
                            }
                            .hidden()
                        }
                    Button("Close") { previewURL = nil }
                        .keyboardShortcut(.cancelAction)
                }
                if let item {
                    HStack(spacing: 8) {
                        Text("\(item.category.title) · \(model.reason(item))").font(.caption).foregroundStyle(.secondary)
                        if let cam = item.camera { Text("· \(cam)").font(.caption).foregroundStyle(.secondary) }
                        if let lens = item.lensModel { Text("· \(lens)").font(.caption).foregroundStyle(.secondary) }
                        if let iso = item.iso { Text("· ISO \(Int(iso))").font(.caption).foregroundStyle(.secondary) }
                    }
                    if let c = editor.critiques[item.url], !c.reason.isEmpty {
                        Label(c.reason, systemImage: "sparkles").font(.caption)
                    }
                }
            }
            .padding(12)
        }
        .overlay(alignment: .bottom) { UndoBar().padding(.bottom, 90) }
        .frame(minWidth: 940, idealWidth: 1240, minHeight: 660, idealHeight: 860)
        .onChange(of: currentURL) { _, _ in
            zoom = 1; pan = .zero; dragStart = .zero; peakingImage = nil
        }
        .task(id: "\(currentURL.path)#\(showPeaking)") {
            guard showPeaking else { peakingImage = nil; return }
            let u = currentURL
            let overlay = await Task.detached(priority: .userInitiated) {
                ImageLoader.thumbnail(url: u, maxPixel: 1024).flatMap { BlurDetector.focusPeakingOverlay(for: $0) }
            }.value
            if u == currentURL { peakingImage = overlay }
        }
    }

    private func move(_ delta: Int, in list: [ScannedImage], from index: Int?) {
        guard let index else { return }
        let next = index + delta
        if list.indices.contains(next) { currentURL = list[next].url }
    }

    /// Performs an action that may remove the current item from the list, then shows the next one.
    private func advanceAfter(_ action: () -> Void) {
        let before = model.filtered
        guard let index = before.firstIndex(where: { $0.url == currentURL }) else { action(); return }
        action()
        let after = model.filtered
        if after.contains(where: { $0.url == currentURL }) { return }
        if after.isEmpty { previewURL = nil; return }
        currentURL = after[min(index, after.count - 1)].url
    }
}

func colorForLabel(_ label: ColorLabel) -> Color {
    switch label {
    case .red: .red
    case .yellow: .yellow
    case .green: .green
    case .blue: .blue
    case .purple: .purple
    }
}

/// Detailed EXIF, focus breakdown and dominant colour palette popover.
struct PhotoInfoPopover: View {
    let url: URL
    let item: ScannedImage?
    let analysis: SceneAnalysis?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(url.lastPathComponent).font(.headline)
            Divider()
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 5) {
                if let cam = analysis?.camera ?? item?.camera {
                    GridRow { Text("Camera").foregroundStyle(.secondary); Text(cam) }
                }
                if let lens = analysis?.lensModel ?? item?.lensModel {
                    GridRow { Text("Lens").foregroundStyle(.secondary); Text(lens) }
                }
                if let a = analysis, a.pixelWidth > 0 {
                    GridRow { Text("Dimensions").foregroundStyle(.secondary); Text("\(a.pixelWidth) × \(a.pixelHeight) px") }
                }
                if let f = analysis?.focalLength ?? item?.focalLength {
                    let eq = analysis?.focalLength35mm.map { " (\(Int($0)) mm eq)" } ?? ""
                    GridRow { Text("Focal length").foregroundStyle(.secondary); Text("\(Int(f)) mm\(eq)") }
                }
                if let n = analysis?.fNumber ?? item?.fNumber {
                    GridRow { Text("Aperture").foregroundStyle(.secondary); Text(String(format: "f/%.1f", n)) }
                }
                if let t = analysis?.exposureTime ?? item?.exposureTime {
                    let s = t < 1 ? "1/\(Int((1 / t).rounded())) s" : String(format: "%.2f s", t)
                    GridRow { Text("Shutter").foregroundStyle(.secondary); Text(s) }
                }
                if let iso = analysis?.iso ?? item?.iso {
                    GridRow { Text("ISO").foregroundStyle(.secondary); Text("\(Int(iso))") }
                }
                if let wb = analysis?.whiteBalanceMode {
                    GridRow { Text("White balance").foregroundStyle(.secondary); Text(wb) }
                }
                if let mm = analysis?.meteringMode {
                    GridRow { Text("Metering").foregroundStyle(.secondary); Text(mm) }
                }
                if let s = item?.score ?? analysis?.sharpness {
                    GridRow { Text("Tile sharpness").foregroundStyle(.secondary); Text(String(format: "%.1f", s)) }
                }
                if let ss = item?.subjectSharpness ?? analysis?.subjectSharpness {
                    GridRow { Text("Subject sharpness").foregroundStyle(.secondary); Text(String(format: "%.1f", ss)) }
                }
                if let fs = item?.faceSharpness ?? analysis?.faceSharpness {
                    GridRow { Text("Face sharpness").foregroundStyle(.secondary); Text(String(format: "%.1f", fs)) }
                }
                if let aniso = analysis?.motionAnisotropy ?? item?.motionAnisotropy {
                    GridRow { Text("Motion anisotropy").foregroundStyle(.secondary); Text(String(format: "%.2f", aniso)) }
                }
            }
            .font(.caption)

            if let colors = analysis?.dominantColors, !colors.isEmpty {
                Divider()
                Text("Dominant Palette").font(.caption.bold()).foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    ForEach(0..<colors.count, id: \.self) { k in
                        let c = colors[k]
                        RoundedRectangle(cornerRadius: 4)
                            .fill(Color(red: c[0], green: c[1], blue: c[2]))
                            .frame(width: 28, height: 20)
                            .overlay(RoundedRectangle(cornerRadius: 4).stroke(.white.opacity(0.25), lineWidth: 1))
                            .help(String(format: "#%02X%02X%02X", Int(c[0] * 255), Int(c[1] * 255), Int(c[2] * 255)))
                    }
                }
            }
        }
        .padding(14)
        .frame(minWidth: 260)
    }
}
