import SwiftUI
import AppKit
import RawmanceCore

/// Settings window (⌘,).
struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettings().tabItem { Label("General", systemImage: "gearshape") }
            ExportSettings().tabItem { Label("Export", systemImage: "square.and.arrow.up") }
            AISettings().tabItem { Label("AI Editor", systemImage: "sparkles") }
        }
        .frame(width: 600, height: 620)
    }
}

// MARK: - General

private struct GeneralSettings: View {
    @Environment(AppModel.self) private var model
    @State private var editCacheCount = EditCache.shared.count

    var body: some View {
        @Bindable var s = SettingsStore.shared
        Form {
            Section("Scanning") {
                Toggle("Also scan JPEG / HEIC / TIFF / PNG", isOn: $s.includeNonRaw)
                Picker("Parallel reads", selection: $s.parallelReads) {
                    Text("2 – slow external HDD").tag(2)
                    Text("4 – external drive").tag(4)
                    Text("8 – fast SSD").tag(8)
                }
            }
            Section("Deleting & Finder") {
                Toggle("Also delete .xmp sidecar files", isOn: $s.trashSidecars)
                Toggle("Delete permanently (skip Trash)", isOn: $s.deletePermanently)
                Toggle("Sync photo status & colour labels to macOS Finder tags", isOn: $s.syncFinderTags)
            }
            Section("Caches") {
                LabeledContent("Blur scores", value: "\(model.cachedCount) images")
                LabeledContent("Scene analysis & AI answers", value: "\(editCacheCount) images")
                HStack {
                    Button("Clear Blur Cache") { model.clearEntireCache() }.disabled(model.isScanning)
                    Button("Clear Analysis & AI Cache") {
                        EditCache.shared.clear(); EditCache.shared.save(); editCacheCount = 0
                    }
                }
                Text("The analysis cache is what keeps AI usage at zero when you re-run Auto Edit or Top Picks.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Export

private struct ExportSettings: View {
    var body: some View {
        @Bindable var s = SettingsStore.shared
        Form {
            Section("Where") {
                Picker("Save edited photos to", selection: $s.outputLocation) {
                    Text("“Edited” folder inside the scanned folder").tag(SettingsStore.OutputLocation.editedSubfolder)
                    Text("A folder I choose").tag(SettingsStore.OutputLocation.customFolder)
                }
                if s.outputLocation == .customFolder {
                    HStack {
                        Text(s.customOutputFolder.isEmpty ? "No folder chosen" : s.customOutputFolder)
                            .lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                        Spacer()
                        Button("Choose…") {
                            let p = NSOpenPanel()
                            p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true
                            if p.runModal() == .OK, let u = p.url { s.customOutputFolder = u.path }
                        }
                    }
                }
                Text("Sub-folders are mirrored. Originals are never changed.").font(.caption).foregroundStyle(.secondary)
            }
            Section("Format") {
                Picker("Preset", selection: $s.exportPreset) {
                    ForEach(ExportPreset.allCases) { Text($0.title).tag($0) }
                }
                if s.exportPreset != .custom {
                    Text("The preset sets format, quality, size and colour space. Choose “Custom” to set them yourself.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Group {
                Picker("File format", selection: $s.exportFormat) {
                    ForEach(ExportOptions.Format.allCases) { Text($0.title).tag($0) }
                }
                LabeledContent("Quality") {
                    HStack {
                        Slider(value: $s.jpegQuality, in: 0.6...1.0, step: 0.05).frame(width: 220)
                        Text("\(Int(s.jpegQuality * 100))%").monospacedDigit().frame(width: 44, alignment: .trailing)
                    }
                }
                Picker("Size", selection: $s.longEdge) {
                    Text("Full resolution").tag(0)
                    Text("6000 px long edge").tag(6000)
                    Text("4096 px long edge").tag(4096)
                    Text("2048 px long edge (web / sharing)").tag(2048)
                }
                Picker("Colour space", selection: $s.colorSpace) {
                    Text("sRGB (best for web & phones)").tag(ExportOptions.ColorSpace.sRGB)
                    Text("Display P3 (wider colour)").tag(ExportOptions.ColorSpace.displayP3)
                }
                }
                .disabled(s.exportPreset != .custom)
                Toggle("Keep camera metadata (EXIF, GPS)", isOn: $s.keepMetadata)
                Toggle("Skip photos already exported with the same edit", isOn: $s.skipAlreadyExported)
            }
            Section("File names") {
                TextField("Name template", text: $s.renameTemplate, prompt: Text("{name}"))
                Text("Tokens: \(SettingsStore.templateTokens.joined(separator: " "))  ·  e.g. {date}_{scene}_{seq}")
                    .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                LabeledContent("Example") {
                    Text(s.fileName(for: URL(fileURLWithPath: "/IMG_0042.CR3"), analysis: nil, recipe: nil, seq: 1, rating: 9)
                         + "." + s.exportOptions.format.fileExtension)
                        .foregroundStyle(.secondary)
                }
            }
            Section("Watermark") {
                TextField("Text", text: $s.watermarkText, prompt: Text("© Your Name"))
                HStack {
                    Text(s.watermarkImagePath.isEmpty ? "No logo" : URL(fileURLWithPath: s.watermarkImagePath).lastPathComponent)
                        .lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                    Spacer()
                    Button("Choose Logo…") {
                        let p = NSOpenPanel()
                        p.allowedContentTypes = [.png, .jpeg, .heic, .tiff]
                        if p.runModal() == .OK, let u = p.url { s.watermarkImagePath = u.path }
                    }
                    if !s.watermarkImagePath.isEmpty { Button("Remove") { s.watermarkImagePath = "" } }
                }
                Picker("Position", selection: $s.watermarkPosition) {
                    ForEach(ExportOptions.WatermarkPosition.allCases) { Text($0.title).tag($0) }
                }
                LabeledContent("Size") {
                    HStack {
                        Slider(value: $s.watermarkSize, in: 1...10, step: 0.5).frame(width: 220)
                        Text(String(format: "%.1f%%", s.watermarkSize)).monospacedDigit().frame(width: 48, alignment: .trailing)
                    }
                }
                LabeledContent("Opacity") {
                    HStack {
                        Slider(value: $s.watermarkOpacity, in: 0.1...1, step: 0.05).frame(width: 220)
                        Text("\(Int(s.watermarkOpacity * 100))%").monospacedDigit().frame(width: 48, alignment: .trailing)
                    }
                }
                Text("Added to exported files only, never to the originals.").font(.caption).foregroundStyle(.secondary)
            }
            Section("Lightroom") {
                Toggle("Also write an XMP sidecar next to RAW originals", isOn: $s.writeXMP)
                Text("Lightroom / Camera Raw then open the RAW with these edits (approximate; white balance stays as shot). Existing sidecars from other apps are never overwritten.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Editing & Contact Sheet") {
                Picker("Default look", selection: $s.defaultStyle) {
                    Text("Automatic (per scene)").tag(EditStyle?.none)
                    ForEach(EditStyle.Family.allCases) { fam in
                        Section(fam.rawValue) { ForEach(fam.styles) { Text($0.title).tag(EditStyle?.some($0)) } }
                    }
                }
                Toggle("Level tilted horizons automatically", isOn: $s.autoStraighten)
                Stepper("PDF Contact Sheet columns: \(s.pdfColumns)", value: $s.pdfColumns, in: 2...6)
                Toggle("PDF Contact Sheet dark theme", isOn: $s.pdfDarkTheme)
                Toggle("Include EXIF & sharpness summary on Contact Sheet", isOn: $s.pdfIncludeEXIF)
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - AI

private struct AISettings: View {
    @State private var apiKey = ""
    /// Provider whose key is in `apiKey`, so a key is never saved under another provider.
    @State private var keyOwner = ""
    @State private var models: [String] = []
    @State private var testResult: String?
    @State private var testOK = false
    @State private var testing = false
    /// Editable copies of the per-provider model and URL (typed text stays as typed).
    @State private var modelDraft = ""
    @State private var urlDraft = ""
    /// Provider the drafts belong to, so switching providers never writes one provider's values to another.
    @State private var draftOwner = ""

    var body: some View {
        @Bindable var s = SettingsStore.shared
        let preset = s.preset
        let _ = s.revision
        Form {
            Section {
                Toggle("Use AI to choose edits and judge Top Picks", isOn: $s.aiEnabled)
                TextField("Global shoot brief (optional)", text: $s.aiShootBrief,
                          prompt: Text("e.g. Moody editorial wedding, warm skin tones, soft shadows"))
                    .disabled(!s.aiEnabled)
                Text(s.aiEnabled
                     ? "The AI only makes the creative choices. Scene detection, exposure, white balance, levelling and rendering all run on your Mac."
                     : "Without AI every photo is still edited automatically, using on-device scene detection and professional presets.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Provider") {
                Picker("Provider", selection: $s.providerID) {
                    Section("On this Mac (free, private)") {
                        ForEach(ProviderPreset.all.filter(\.isLocal)) { Text($0.name).tag($0.id) }
                    }
                    Section("Cloud") {
                        ForEach(ProviderPreset.all.filter { !$0.isLocal }) { Text($0.name).tag($0.id) }
                    }
                }
                if !preset.note.isEmpty || preset.keyHelpURL != nil {
                    HStack(alignment: .firstTextBaseline) {
                        Text(.init(preset.note)).font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        if let link = preset.keyHelpURL, let url = URL(string: link) {
                            Link(preset.isLocal ? "Download" : "Get API key", destination: url).font(.caption)
                        }
                    }
                }

                LabeledContent("Model") {
                    HStack {
                        TextField("Model", text: $modelDraft,
                                  prompt: Text(preset.defaultModel.isEmpty ? "model name" : preset.defaultModel))
                            .labelsHidden()
                            .onChange(of: modelDraft) { _, new in
                                guard draftOwner == SettingsStore.shared.providerID else { return }
                                SettingsStore.shared.setModel(new, for: draftOwner)
                            }
                        if !models.isEmpty {
                            Menu {
                                ForEach(models, id: \.self) { m in Button(m) { modelDraft = m } }
                            } label: { Image(systemName: "chevron.up.chevron.down") }
                                .menuStyle(.borderlessButton).fixedSize()
                        }
                        Button("Refresh") { Task { await loadModels() } }
                            .fixedSize()
                            .help("List the models this provider offers (for local servers: the installed models)")
                    }
                }
                LabeledContent("Server URL") {
                    HStack {
                        TextField("Server URL", text: $urlDraft, prompt: Text(preset.baseURL))
                            .labelsHidden()
                            .autocorrectionDisabled()
                            .onChange(of: urlDraft) { _, new in
                                guard draftOwner == SettingsStore.shared.providerID else { return }
                                // The default URL is stored as "" so a later change of the default still applies.
                                let v = new.trimmingCharacters(in: .whitespacesAndNewlines)
                                SettingsStore.shared.setBaseURL(v == preset.baseURL ? "" : v, for: draftOwner)
                                testResult = nil
                            }
                        Button("Default") { urlDraft = preset.baseURL }
                            .fixedSize()
                            .disabled(urlDraft.trimmingCharacters(in: .whitespaces) == preset.baseURL)
                            .help("Use \(preset.baseURL)")
                    }
                }
                if let issue = urlIssue(preset) {
                    Label(issue, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(.orange)
                } else if preset.isLocal || preset.id == "custom" {
                    Text("Requests go to \(currentConfig().baseURL.absoluteString)/chat/completions. For a server on another Mac use its address, e.g. http://192.168.1.20:11434 (start Ollama there with OLLAMA_HOST=0.0.0.0).")
                        .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                }
                if preset.needsKey || preset.id == "custom" {
                    LabeledContent("API key") {
                        SecureField("", text: $apiKey, prompt: Text(preset.needsKey ? "required" : "optional"))
                            .onChange(of: apiKey) { _, new in
                                guard keyOwner == SettingsStore.shared.providerID else { return }
                                KeychainStore.setKey(new, for: keyOwner)
                            }
                    }
                }
                HStack {
                    Button(testing ? "Testing…" : "Test Connection") { Task { await test() } }.disabled(testing)
                    if let testResult {
                        Image(systemName: testOK ? "checkmark.circle.fill" : "xmark.octagon.fill")
                            .foregroundStyle(testOK ? .green : .red)
                        Text(testResult).font(.caption).lineLimit(6).textSelection(.enabled)
                    }
                }
                if !s.aiEnabled {
                    Text("AI is off: you can set up and test the provider now; turn AI on above to use it.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }

            Section("Keep AI usage low") {
                Stepper("At most \(s.maxAICallsPerBatch) AI calls per Auto Edit run", value: $s.maxAICallsPerBatch, in: 1...1000, step: 5)
                Toggle("Group similar photos (one AI decision per scene)", isOn: $s.groupSimilar)
                if s.groupSimilar {
                    Stepper("New scene after \(Int(s.groupGapSeconds)) s without shooting", value: $s.groupGapSeconds, in: 10...900, step: 10)
                }
                Toggle("Let the AI review its own edit (+1 call per scene)", isOn: $s.reviewPass)
                Toggle("Send a small preview image (768 px)", isOn: $s.sendImages)
                if !s.sendImages {
                    Text("Only text is sent: detected labels, light, camera settings and brightness statistics.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Stepper("“AI Judge” on Top Picks: at most \(s.topPicksCount) photos per click", value: $s.topPicksCount, in: 3...50)
                Text("Photos past the call limit get the on-device edit. Answers are cached, so running again costs nothing. Typical shoot of 500 photos: 15–40 calls.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .disabled(!s.aiEnabled)
        }
        .formStyle(.grouped)
        .onAppear { reload() }
        .onChange(of: s.providerID) { _, _ in reload() }
    }

    private func reload() {
        let id = SettingsStore.shared.providerID
        let s = SettingsStore.shared
        draftOwner = ""
        modelDraft = s.model(for: id)
        let stored = s.baseURL(for: id)
        urlDraft = stored.isEmpty ? s.preset.baseURL : stored
        draftOwner = id
        keyOwner = id
        apiKey = KeychainStore.key(for: id)
        models = []
        testResult = nil
    }

    private func currentConfig() -> AIConfig {
        let s = SettingsStore.shared, p = s.preset
        return p.config(model: modelDraft, baseURL: urlDraft, apiKey: apiKey)
    }

    /// A reason the typed Server URL can't be used, or nil when it's fine.
    private func urlIssue(_ p: ProviderPreset) -> String? {
        let t = urlDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return nil }
        guard ProviderPreset.normalizedURL(t, local: p.isLocal) != nil else {
            return "“\(t)” isn't a valid URL, so the default \(p.baseURL) is used. Example: http://localhost:11434"
        }
        return nil
    }

    private func loadModels() async {
        do {
            models = try await AIClient(config: currentConfig()).listModels()
            if models.isEmpty { testOK = false; testResult = "No models found." }
        } catch {
            testOK = false; testResult = error.localizedDescription
        }
    }

    private func test() async {
        testing = true
        defer { testing = false }
        do {
            testResult = try await AIEditor(client: AIClient(config: currentConfig())).testConnection()
            testOK = true
        } catch {
            testOK = false
            testResult = error.localizedDescription
        }
    }
}
