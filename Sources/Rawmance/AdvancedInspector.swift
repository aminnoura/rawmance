import SwiftUI
import AppKit
import UniformTypeIdentifiers
import RawmanceCore

/// Tabs of the editor's inspector. Basic is the original panel, untouched; every expert tool lives in Advanced.
enum InspectorTab: String, CaseIterable, Identifiable {
    case basic, advanced
    var id: String { rawValue }
    var title: String { self == .basic ? "Basic" : "Advanced" }
}

/// Collapsible section; which ones are open is remembered across photos and launches.
struct InspectorSection<Content: View>: View {
    let title: String
    var help: String?
    @Binding var openSections: String
    @ViewBuilder let content: () -> Content

    private var isOpen: Bool { openSections.split(separator: "|").contains(Substring(title)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                var set = openSections.split(separator: "|").map(String.init)
                if let i = set.firstIndex(of: title) { set.remove(at: i) } else { set.append(title) }
                openSections = set.joined(separator: "|")
            } label: {
                HStack {
                    Text(title).font(.headline)
                    Spacer()
                    Image(systemName: isOpen ? "chevron.down" : "chevron.right")
                        .font(.caption.bold()).foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(help ?? "")
            if isOpen { content() }
        }
    }
}

/// The Advanced tab: RawTherapee-style expert tools, and Selective Editing (local adjustment spots).
struct AdvancedInspector: View {
    @Binding var working: EditRecipe?
    @Binding var selectedSpot: UUID?
    @Binding var maskOverlay: MaskOverlay?
    let isRAW: Bool
    var onLUTsChanged: () -> Void = {}

    enum Page: String, CaseIterable, Identifiable {
        case tools, selective
        var id: String { rawValue }
        var title: String { self == .tools ? "Tools" : "Selective Editing" }
    }
    @AppStorage("advancedInspectorPage") private var page: Page = .tools
    @AppStorage("advancedOpenSections") private var open = "Wavelet Levels|Sharpening|Spot Shape|Spot Selection|Spot Adjustments"
    @State private var importError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Picker("Page", selection: $page) {
                ForEach(Page.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden()
            .onChange(of: page) { _, p in if p == .tools, maskOverlay?.isSpotOverlay == true { maskOverlay = nil } }
            switch page {
            case .tools: tools
            case .selective: SelectiveInspector(working: $working, selected: $selectedSpot, maskOverlay: $maskOverlay, open: $open)
            }
        }
        .alert("Import", isPresented: Binding(get: { importError != nil }, set: { if !$0 { importError = nil } })) {
            Button("OK") { importError = nil }
        } message: { Text(importError ?? "") }
    }

    // MARK: Bindings

    private func bind<T>(_ kp: WritableKeyPath<AdvancedSettings, T>, _ fallback: T) -> Binding<T> {
        Binding(get: { working?.advanced[keyPath: kp] ?? fallback }, set: { working?.advanced[keyPath: kp] = $0 })
    }

    /// One entry of a list setting (stored empty when all zero).
    private func entry(_ kp: WritableKeyPath<AdvancedSettings, [Double]>, _ k: Int, count: Int) -> Binding<Double> {
        Binding(get: {
            let a = working?.advanced[keyPath: kp] ?? []
            return k < a.count ? a[k] : 0
        }, set: { v in
            guard var a = working?.advanced[keyPath: kp] else { return }
            if a.count < count { a += Array(repeating: 0, count: count - a.count) }
            a[k] = v
            working?.advanced[keyPath: kp] = a.allSatisfy { $0 == 0 } ? [] : a
        })
    }

    /// One coefficient of a channel-mixer row.
    private func mixer(_ kp: WritableKeyPath<AdvancedSettings, [Double]>, _ k: Int) -> Binding<Double> {
        Binding(get: {
            let a = working?.advanced[keyPath: kp] ?? []
            return a.count == 3 ? a[k] : 0
        }, set: { v in
            guard var a = working?.advanced[keyPath: kp], a.count == 3 else { return }
            a[k] = v
            working?.advanced[keyPath: kp] = a
        })
    }

    private var adv: AdvancedSettings { working?.advanced ?? AdvancedSettings() }
    private func pct(_ v: Double) -> String { "\(Int(v.rounded()))%" }

    // MARK: Tools

    @ViewBuilder private var tools: some View {
        InspectorSection(title: "Wavelet Levels", help: "RawTherapee › Advanced › Wavelet Levels › Contrast", openSections: $open) {
            HStack(spacing: 6) {
                Button("Contrast −") { stepWavelets(-10) }
                Button("Neutral") { working?.advanced.waveletContrast = [] }
                Button("Contrast +") { stepWavelets(10) }
            }
            .controlSize(.small).frame(maxWidth: .infinity)
            ForEach(0..<AdvancedSettings.waveletLevels, id: \.self) { k in
                let label = k == 0 ? "1 (Finest)" : k == AdvancedSettings.waveletLevels - 1 ? "\(k + 1) (Coarsest)" : "\(k + 1)"
                AdjustSlider(title: label, value: entry(\.waveletContrast, k, count: AdvancedSettings.waveletLevels), range: -100...100)
            }
            Toggle("Brightness only (no colour noise)", isOn: bind(\.waveletLumaOnly, true))
            Text("Each level is a band of detail size: 1 = pores and texture, 7 = large shapes.")
                .font(.caption).foregroundStyle(.secondary)
        }
        InspectorSection(title: "Tone Equalizer", help: "RawTherapee › Exposure › Tone Equalizer", openSections: $open) {
            ForEach(0..<AdvancedSettings.toneBands.count, id: \.self) { k in
                AdjustSlider(title: AdvancedSettings.toneBands[k], value: entry(\.toneEqualizer, k, count: AdvancedSettings.toneBands.count),
                             range: -100...100, format: { String(format: "%+.1f EV", $0 / 50) })
            }
            AdjustSlider(title: "Regularization", value: bind(\.toneEqSmoothing, 40), range: 0...100, neutral: 40)
                .help("Higher follows large areas instead of every detail (keeps local contrast)")
            AdjustSlider(title: "Pivot", value: bind(\.toneEqPivot, 0), range: -3...3, format: { String(format: "%+.1f EV", $0) })
        }
        InspectorSection(title: "Shadows / Highlights", help: "RawTherapee › Exposure › Shadows/Highlights", openSections: $open) {
            AdjustSlider(title: "Highlights", value: bind(\.shHighlights, 0), range: 0...100)
            AdjustSlider(title: "Tonal Width", value: bind(\.shHighlightWidth, 70), range: 10...100, neutral: 70)
            AdjustSlider(title: "Shadows", value: bind(\.shShadows, 0), range: 0...100)
            AdjustSlider(title: "Tonal Width", value: bind(\.shShadowWidth, 30), range: 10...100, neutral: 30)
            AdjustSlider(title: "Radius", value: bind(\.shRadius, 40), range: 0...100, neutral: 40)
        }
        InspectorSection(title: "Dynamic Range Compression", help: "RawTherapee › Exposure › Dynamic Range Compression", openSections: $open) {
            AdjustSlider(title: "Amount", value: bind(\.drcAmount, 0), range: 0...100)
            AdjustSlider(title: "Detail", value: bind(\.drcDetail, 50), range: 0...100, neutral: 50)
            AdjustSlider(title: "Anchor", value: bind(\.drcAnchor, 50), range: 0...100, neutral: 50)
        }
        InspectorSection(title: "Local Contrast", help: "RawTherapee › Exposure › Local Contrast", openSections: $open) {
            AdjustSlider(title: "Amount", value: bind(\.lcAmount, 0), range: 0...100)
            AdjustSlider(title: "Radius", value: bind(\.lcRadius, 40), range: 0...100, neutral: 40)
            AdjustSlider(title: "Darkness Level", value: bind(\.lcDarkness, 100), range: 0...300, neutral: 100, format: pct)
            AdjustSlider(title: "Lightness Level", value: bind(\.lcLightness, 100), range: 0...300, neutral: 100, format: pct)
        }
        InspectorSection(title: "Sharpening", help: "RawTherapee › Detail › Sharpening and Microcontrast", openSections: $open) {
            Picker("Method", selection: bind(\.sharpMethod, .deconvolution)) {
                Text("RL Deconvolution").tag(AdvancedSettings.SharpenMethod.deconvolution)
                Text("Unsharp Mask").tag(AdvancedSettings.SharpenMethod.unsharpMask)
            }
            AdjustSlider(title: "Amount", value: bind(\.sharpAmount, 0), range: 0...100)
            AdjustSlider(title: "Radius", value: bind(\.sharpRadius, 0.75), range: 0.3...3, neutral: 0.75,
                         format: { String(format: "%.2f px", $0) })
            if adv.sharpMethod == .deconvolution {
                AdjustSlider(title: "Iterations", value: bind(\.sharpIterations, 20), range: 5...50, neutral: 20)
                AdjustSlider(title: "Damping", value: bind(\.sharpDamping, 0), range: 0...100)
            } else {
                AdjustSlider(title: "Halo Control", value: bind(\.sharpHaloControl, 0), range: 0...100)
            }
            AdjustSlider(title: "Contrast Threshold", value: bind(\.sharpThreshold, 20), range: 0...100, neutral: 20)
                .help("Only edges with at least this much contrast are sharpened (skies, skin and noise stay smooth)")
            Text("Microcontrast").font(.subheadline.bold())
            AdjustSlider(title: "Strength", value: bind(\.microContrast, 0), range: 0...100)
            AdjustSlider(title: "Uniformity", value: bind(\.microUniformity, 30), range: 0...100, neutral: 30)
        }
        InspectorSection(title: "Noise Reduction", help: "RawTherapee › Detail › Impulse / Chrominance noise reduction", openSections: $open) {
            AdjustSlider(title: "Impulse (hot pixels)", value: bind(\.impulseNR, 0), range: 0...100)
            AdjustSlider(title: "Chrominance (colour blotches)", value: bind(\.chromaNR, 0), range: 0...100)
        }
        InspectorSection(title: "Portrait Light", help: "Lights faces found in the photo: dark eye sockets under spotlights or top light", openSections: $open) {
            Toggle("Auto face brightness", isOn: bind(\.exposeForFaces, false))
                .help("Measures the faces and brings each to a natural brightness on its own: spotlit faces calm down, faces in shadow open up; the room and artwork keep their exposure")
            AdjustSlider(title: "Face Brightness", value: bind(\.faceExposure, 0), range: -1...1,
                         format: { String(format: "%+.2f EV", $0) })
                .help("Brightens or darkens the faces only (added to the automatic amount)")
            AdjustSlider(title: "Eye Light", value: bind(\.eyeLight, 0), range: 0...100)
                .help("Brightens the eye sockets so eyes stay visible under top light")
            AdjustSlider(title: "Face Light", value: bind(\.faceLight, 0), range: 0...100)
                .help("Opens the shadows on faces only")
        }
        InspectorSection(title: "RAW Development", help: "RawTherapee › Raw tab and lens profile correction", openSections: $open) {
            if !isRAW { Text("These apply to RAW files only.").font(.caption).foregroundStyle(.secondary) }
            Group {
                Toggle("Lens profile correction", isOn: bind(\.rawLensCorrection, true))
                AdjustSlider(title: "Camera Tone Curve", value: bind(\.rawBoost, 100), range: 0...100, neutral: 100, format: pct)
                    .help("Lower gives a flatter, more linear starting point")
                AdjustSlider(title: "Shadow Boost", value: bind(\.rawShadowBoost, 100), range: 0...200, neutral: 100, format: pct)
                AdjustSlider(title: "RAW Sharpening", value: bind(\.rawSharpness, 100), range: 0...200, neutral: 100, format: pct)
                AdjustSlider(title: "Moiré Reduction", value: bind(\.rawMoire, 0), range: 0...100)
                Toggle("Manual noise reduction", isOn: bind(\.rawManualNR, false))
                if adv.rawManualNR {
                    AdjustSlider(title: "Luminance", value: bind(\.rawLuminanceNR, 0), range: 0...100)
                    AdjustSlider(title: "Colour", value: bind(\.rawColorNR, 0), range: 0...100)
                }
            }
            .disabled(!isRAW)
        }
        InspectorSection(title: "Tone Curve Mode", help: "RawTherapee › Exposure › Tone curve mode (applies to the RGB tone curve)", openSections: $open) {
            Picker("Mode", selection: bind(\.curveMode, .standard)) {
                Text("Standard").tag(AdvancedSettings.CurveMode.standard)
                Text("Film-like (keeps hue)").tag(AdvancedSettings.CurveMode.filmLike)
                Text("Luminance (keeps colour)").tag(AdvancedSettings.CurveMode.luminance)
            }
            Text("How the RGB tone curve of the Basic tab acts: standard curves also change saturation and hue.")
                .font(.caption).foregroundStyle(.secondary)
        }
        InspectorSection(title: "Vibrance", help: "RawTherapee › Color › Vibrance", openSections: $open) {
            AdjustSlider(title: "Pastel Tones", value: bind(\.pastelTones, 0), range: -100...100)
            AdjustSlider(title: "Saturated Tones", value: bind(\.saturatedTones, 0), range: -100...100)
            Toggle("Protect skin tones", isOn: bind(\.protectSkin, true))
        }
        InspectorSection(title: "Channel Mixer", help: "RawTherapee › Color › Channel Mixer", openSections: $open) {
            ForEach(Array([("Red", \AdvancedSettings.mixerRed), ("Green", \.mixerGreen), ("Blue", \.mixerBlue)].enumerated()),
                    id: \.offset) { row, item in
                Text("\(item.0) output").font(.subheadline.bold())
                ForEach(0..<3, id: \.self) { k in
                    AdjustSlider(title: ["Red", "Green", "Blue"][k], value: mixer(item.1, k), range: -200...200,
                                 neutral: row == k ? 100 : 0, format: pct)
                }
            }
            Button("Reset Mixer") {
                working?.advanced.mixerRed = [100, 0, 0]; working?.advanced.mixerGreen = [0, 100, 0]; working?.advanced.mixerBlue = [0, 0, 100]
            }
            .disabled(!adv.hasChannelMixer)
        }
        InspectorSection(title: "Black & White", help: "RawTherapee › Color › Black-and-White (channel mixer method)", openSections: $open) {
            Toggle("Black & white", isOn: bind(\.bwEnabled, false))
            if adv.bwEnabled {
                Menu("Filter: \(bwPresetName)") {
                    ForEach(Self.bwPresets, id: \.0) { p in
                        Button(p.0) {
                            working?.advanced.bwRed = p.1; working?.advanced.bwGreen = p.2; working?.advanced.bwBlue = p.3
                        }
                    }
                }
                AdjustSlider(title: "Red", value: bind(\.bwRed, 30), range: -100...200, neutral: 30, format: pct)
                AdjustSlider(title: "Green", value: bind(\.bwGreen, 59), range: -100...200, neutral: 59, format: pct)
                AdjustSlider(title: "Blue", value: bind(\.bwBlue, 11), range: -100...200, neutral: 11, format: pct)
            }
        }
        InspectorSection(title: "Soft Light", help: "RawTherapee › Color › Soft Light", openSections: $open) {
            AdjustSlider(title: "Strength", value: bind(\.softLight, 0), range: 0...100)
        }
        InspectorSection(title: "Perspective", help: "RawTherapee › Transform › Perspective", openSections: $open) {
            AdjustSlider(title: "Vertical", value: bind(\.perspectiveVertical, 0), range: -100...100)
                .help("+ straightens buildings that lean in at the top")
            AdjustSlider(title: "Horizontal", value: bind(\.perspectiveHorizontal, 0), range: -100...100)
        }
        InspectorSection(title: "Film Simulation", help: "RawTherapee › Color › Film Simulation (HaldCLUT)", openSections: $open) {
            Text("Import HaldCLUT images (.png / .tif), e.g. RawTherapee's film simulation collection. They become LUTs you pick in Basic › Look › LUT.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Button("Import HaldCLUT…") { importHald() }.controlSize(.small)
        }
        Button("Reset All Advanced Tools") { working?.advanced = AdvancedSettings() }
            .disabled(adv == AdvancedSettings())
    }

    private func stepWavelets(_ d: Double) {
        guard working != nil else { return }
        let n = AdvancedSettings.waveletLevels
        var a = working!.advanced.waveletContrast
        if a.count < n { a += Array(repeating: 0, count: n - a.count) }
        a = a.map { min(max($0 + d, -100), 100) }
        working?.advanced.waveletContrast = a.allSatisfy { $0 == 0 } ? [] : a
    }

    static let bwPresets: [(String, Double, Double, Double)] = [
        ("Neutral (luminance)", 30, 59, 11), ("Red filter", 80, 20, 0), ("Orange filter", 60, 40, 0),
        ("Yellow filter", 45, 55, 0), ("Green filter", 20, 70, 10), ("Blue filter", 10, 20, 70),
        ("Infrared", -40, 200, -60), ("High contrast", 90, 30, -20),
    ]

    private var bwPresetName: String {
        Self.bwPresets.first { $0.1 == adv.bwRed && $0.2 == adv.bwGreen && $0.3 == adv.bwBlue }?.0 ?? "Custom"
    }

    private func importHald() {
        let p = NSOpenPanel()
        p.allowsMultipleSelection = true
        p.allowedContentTypes = [.png, .tiff]
        guard p.runModal() == .OK else { return }
        var last: String?
        for u in p.urls {
            do { last = try LUTLibrary.importHald(from: u) } catch { importError = error.localizedDescription }
        }
        onLUTsChanged()
        if let last { working?.lutName = last; working?.lutAmount = 1 }
    }
}

extension MaskOverlay {
    var isSpotOverlay: Bool { if case .spot = self { true } else { false } }
}

// MARK: - Selective editing

/// RawTherapee-style Selective Editing: a list of spots, each a shape with a soft transition, a colour
/// scope and a brightness range, and its own adjustments.
struct SelectiveInspector: View {
    @Binding var working: EditRecipe?
    @Binding var selected: UUID?
    @Binding var maskOverlay: MaskOverlay?
    @Binding var open: String

    private var spots: [SelectiveSpot] { working?.spots ?? [] }
    private var current: SelectiveSpot? { spots.first { $0.id == selected } }

    var body: some View {
        Text("Add a spot, then drag it on the photo. Lower Scope to change only colours like the one under its centre.")
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        HStack {
            Menu("Add Spot") {
                Button("Ellipse") { add(.ellipse, .normal) }
                Button("Rectangle") { add(.rectangle, .normal) }
                Button("Whole Image (colour range)") { add(.ellipse, .fullImage) }
                Button("Excluding (protect an area)") { add(.ellipse, .excluding) }
            }
            .disabled(working == nil || spots.count >= EditRecipe.maxSpots)
            Spacer()
        }
        if spots.isEmpty {
            Text("No spots yet.").font(.callout).foregroundStyle(.secondary)
        }
        ForEach(spots) { s in
            HStack(spacing: 6) {
                Toggle("", isOn: spotBinding(s.id, \.enabled, true)).labelsHidden().toggleStyle(.checkbox)
                Image(systemName: icon(s)).foregroundStyle(.secondary)
                Text(s.name).lineLimit(1)
                Spacer()
                Button { duplicate(s) } label: { Image(systemName: "plus.square.on.square") }
                    .buttonStyle(.borderless).help("Duplicate")
                    .disabled(spots.count >= EditRecipe.maxSpots)
                Button { delete(s.id) } label: { Image(systemName: "trash") }
                    .buttonStyle(.borderless).help("Delete")
            }
            .padding(.vertical, 3).padding(.horizontal, 6)
            .background(s.id == selected ? Color.accentColor.opacity(0.25) : Color.clear, in: .rect(cornerRadius: 5))
            .contentShape(Rectangle())
            .onTapGesture { select(s.id) }
        }
        if let s = current {
            spotControls(s)
        }
    }

    @ViewBuilder private func spotControls(_ s: SelectiveSpot) -> some View {
        let id = s.id
        InspectorSection(title: "Spot Shape", openSections: $open) {
            TextField("Name", text: spotBinding(id, \.name, "")).textFieldStyle(.roundedBorder)
            Picker("Method", selection: spotBinding(id, \.mode, .normal)) {
                Text("Normal").tag(SelectiveSpot.Mode.normal)
                Text("Excluding (restore)").tag(SelectiveSpot.Mode.excluding)
                Text("Whole image").tag(SelectiveSpot.Mode.fullImage)
            }
            if s.mode != .fullImage {
                Picker("Shape", selection: spotBinding(id, \.shape, .ellipse)) {
                    Text("Ellipse").tag(SelectiveSpot.Shape.ellipse)
                    Text("Rectangle").tag(SelectiveSpot.Shape.rectangle)
                }
                .pickerStyle(.segmented)
                AdjustSlider(title: "Width", value: spotBinding(id, \.width, 0.2), range: 0.01...1, neutral: 0.2,
                             format: { "\(Int(($0 * 200).rounded()))%" })
                AdjustSlider(title: "Height", value: spotBinding(id, \.height, 0.2), range: 0.01...1, neutral: 0.2,
                             format: { "\(Int(($0 * 200).rounded()))%" })
                AdjustSlider(title: "Angle", value: spotBinding(id, \.angle, 0), range: -180...180, format: { "\(Int($0.rounded()))°" })
                AdjustSlider(title: "Transition", value: spotBinding(id, \.feather, 50), range: 1...100, neutral: 50,
                             format: { "\(Int($0.rounded()))%" })
            }
            AdjustSlider(title: "Centre X", value: spotBinding(id, \.centerX, 0.5), range: 0...1, neutral: 0.5,
                         format: { "\(Int(($0 * 100).rounded()))%" })
            AdjustSlider(title: "Centre Y", value: spotBinding(id, \.centerY, 0.5), range: 0...1, neutral: 0.5,
                         format: { "\(Int(($0 * 100).rounded()))%" })
        }
        InspectorSection(title: "Spot Selection", openSections: $open) {
            Toggle("Show mask", isOn: Binding(get: { maskOverlay == .spot(id) }, set: { maskOverlay = $0 ? .spot(id) : nil }))
            AdjustSlider(title: "Scope (colour)", value: spotBinding(id, \.scope, 100), range: 0...100, neutral: 100)
                .help("100 = every colour in the shape; lower = only colours close to the one under the centre (ΔE)")
            AdjustSlider(title: "Brightness From", value: spotBinding(id, \.lumaLow, 0), range: 0...100, format: { "\(Int($0.rounded()))%" })
            AdjustSlider(title: "Brightness To", value: spotBinding(id, \.lumaHigh, 100), range: 0...100, neutral: 100,
                         format: { "\(Int($0.rounded()))%" })
        }
        if s.mode != .excluding {
            InspectorSection(title: "Spot Adjustments", openSections: $open) {
                AdjustSlider(title: "Exposure", value: spotBinding(id, \.exposure, 0), range: -2...2, format: { String(format: "%+.2f EV", $0) })
                AdjustSlider(title: "Contrast", value: spotBinding(id, \.contrast, 0), range: -50...50)
                AdjustSlider(title: "Highlights", value: spotBinding(id, \.highlights, 0), range: -100...100)
                AdjustSlider(title: "Shadows", value: spotBinding(id, \.shadows, 0), range: -100...100)
                AdjustSlider(title: "Temperature", value: spotBinding(id, \.temperature, 0), range: -2000...2000,
                             format: { "\($0 >= 0.5 ? "+" : "")\(Int($0.rounded())) K" })
                AdjustSlider(title: "Tint", value: spotBinding(id, \.tint, 0), range: -50...50)
                AdjustSlider(title: "Vibrance", value: spotBinding(id, \.vibrance, 0), range: -50...80)
                AdjustSlider(title: "Saturation", value: spotBinding(id, \.saturation, 0), range: -100...100)
                AdjustSlider(title: "Hue Shift", value: spotBinding(id, \.hue, 0), range: -180...180, format: { "\(Int($0.rounded()))°" })
                AdjustSlider(title: "Clarity", value: spotBinding(id, \.clarity, 0), range: -100...100)
                AdjustSlider(title: "Texture / Sharpness", value: spotBinding(id, \.texture, 0), range: -100...100)
                AdjustSlider(title: "Blur", value: spotBinding(id, \.blur, 0), range: 0...100)
                Button("Reset Adjustments") { resetAdjustments(id) }
            }
        }
    }

    private func spotBinding<T>(_ id: UUID, _ kp: WritableKeyPath<SelectiveSpot, T>, _ fallback: T) -> Binding<T> {
        Binding(get: { working?.spots.first { $0.id == id }?[keyPath: kp] ?? fallback },
                set: { v in
                    guard let i = working?.spots.firstIndex(where: { $0.id == id }) else { return }
                    working?.spots[i][keyPath: kp] = v
                })
    }

    private func icon(_ s: SelectiveSpot) -> String {
        switch s.mode {
        case .fullImage: "photo"
        case .excluding: "circle.slash"
        case .normal: s.shape == .ellipse ? "circle.dashed" : "rectangle.dashed"
        }
    }

    private func select(_ id: UUID) {
        selected = id
        if maskOverlay?.isSpotOverlay == true { maskOverlay = .spot(id) }
    }

    private func add(_ shape: SelectiveSpot.Shape, _ mode: SelectiveSpot.Mode) {
        guard working != nil else { return }
        var s = SelectiveSpot()
        s.shape = shape; s.mode = mode
        // A whole-image spot selects by colour only, so it starts with a narrow scope.
        if mode == .fullImage { s.scope = 30 }
        s.name = "\(mode == .excluding ? "Exclude" : mode == .fullImage ? "Colour range" : "Spot") \(spots.count + 1)"
        working?.spots.append(s)
        select(s.id)
    }

    private func duplicate(_ s: SelectiveSpot) {
        var copy = s
        copy.id = UUID(); copy.name = s.name + " copy"
        copy.centerX = min(copy.centerX + 0.05, 1); copy.centerY = min(copy.centerY + 0.05, 1)
        working?.spots.append(copy)
        select(copy.id)
    }

    private func delete(_ id: UUID) {
        working?.spots.removeAll { $0.id == id }
        if maskOverlay == .spot(id) { maskOverlay = nil }
        if selected == id { selected = working?.spots.last?.id }
    }

    private func resetAdjustments(_ id: UUID) {
        guard let i = working?.spots.firstIndex(where: { $0.id == id }), let old = working?.spots[i] else { return }
        var fresh = SelectiveSpot()
        fresh.id = old.id; fresh.name = old.name; fresh.enabled = old.enabled; fresh.shape = old.shape; fresh.mode = old.mode
        fresh.centerX = old.centerX; fresh.centerY = old.centerY; fresh.width = old.width; fresh.height = old.height
        fresh.angle = old.angle; fresh.feather = old.feather; fresh.scope = old.scope
        fresh.lumaLow = old.lumaLow; fresh.lumaHigh = old.lumaHigh
        working?.spots[i] = fresh
    }
}

/// The selected spot drawn over the photo: drag anywhere to move it, the handles to resize it.
struct SpotOverlay: View {
    @Binding var spot: SelectiveSpot
    let imageSize: CGSize
    /// Part of the frame shown (normalised, top-left origin): the crop, or the whole frame.
    let shown: CGRect

    var body: some View {
        GeometryReader { geo in
            let fit = CropOverlay.fitRect(imageSize, in: geo.size)
            let c = CGPoint(x: fit.minX + (spot.centerX - shown.minX) / shown.width * fit.width,
                            y: fit.minY + (spot.centerY - shown.minY) / shown.height * fit.height)
            let ax = spot.width / shown.width * fit.width, ay = spot.height / shown.height * fit.height
            let t = spot.angle * .pi / 180
            // Axes on screen (y down); the angle is counter-clockwise.
            let u = CGVector(dx: cos(t), dy: -sin(t)), v = CGVector(dx: sin(t), dy: cos(t))
            let inner = spot.shape == .ellipse ? 1 - spot.feather / 100 : 1 - spot.feather / 200
            ZStack {
                Color.white.opacity(0.001)
                    .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("spot")).onChanged { g in
                        spot.centerX = min(max(shown.minX + (g.location.x - fit.minX) / fit.width * shown.width, 0), 1)
                        spot.centerY = min(max(shown.minY + (g.location.y - fit.minY) / fit.height * shown.height, 0), 1)
                    })
                if spot.mode != .fullImage {
                    outline.stroke(Color.white, lineWidth: 1.5).shadow(radius: 1.5)
                        .frame(width: max(2 * ax, 1), height: max(2 * ay, 1)).rotationEffect(.radians(-t)).position(c).allowsHitTesting(false)
                    outline.stroke(Color.white.opacity(0.7), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                        .frame(width: max(2 * ax * inner, 1), height: max(2 * ay * inner, 1)).rotationEffect(.radians(-t)).position(c).allowsHitTesting(false)
                    handle(at: CGPoint(x: c.x + u.dx * ax, y: c.y + u.dy * ax)) { p in
                        let proj = (p.x - c.x) * u.dx + (p.y - c.y) * u.dy
                        spot.width = min(max(proj / fit.width * shown.width, 0.01), 1.5)
                    }
                    handle(at: CGPoint(x: c.x + v.dx * ay, y: c.y + v.dy * ay)) { p in
                        let proj = (p.x - c.x) * v.dx + (p.y - c.y) * v.dy
                        spot.height = min(max(proj / fit.height * shown.height, 0.01), 1.5)
                    }
                }
                Circle().fill(spot.mode == .excluding ? Color.red : Color.white).frame(width: 12, height: 12)
                    .overlay(Circle().stroke(Color.black.opacity(0.5), lineWidth: 1))
                    .position(c).allowsHitTesting(false)
            }
            .coordinateSpace(name: "spot")
        }
    }

    private var outline: AnyShape { spot.shape == .ellipse ? AnyShape(Ellipse()) : AnyShape(Rectangle()) }

    private func handle(at p: CGPoint, _ drag: @escaping (CGPoint) -> Void) -> some View {
        RoundedRectangle(cornerRadius: 2).fill(Color.white).frame(width: 12, height: 12).shadow(radius: 1.5)
            .position(p)
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("spot")).onChanged { drag($0.location) })
    }
}
