import SwiftUI
import RawmanceCore

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Set by the app so deletions still inside their undo window are carried out on quit.
    @MainActor static var onQuit: (() -> Void)?

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { Self.onQuit?() }
        MainActor.assumeIsolated { AlignModel.shared.flushSave() }
        ScoreCache.shared.save() // flush any scores not yet written
        EditCache.shared.save()
        AnalysisWorkerPool.shared.shutdown()
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

/// Started from main.swift (which first checks whether this process is an analysis helper).
struct RawmanceApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model = AppModel()
    @State private var editor = EditModel(settings: .shared)

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(model)
                .environment(editor)
                .frame(minWidth: 1000, minHeight: 640)
                .onAppear { [model, editor] in
                    AppDelegate.onQuit = { model.commitAllDeletes() }
                    editor.ratingsProvider = { [weak model] in
                        guard let model else { return [:] }
                        var d: [URL: Int] = [:]
                        for i in model.results { let r = model.rating(i); if r > 0 { d[i.url] = r } }
                        return d
                    }
                }
        }
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Choose Folder…") { model.chooseFolder() }
                    .keyboardShortcut("o")
                Menu("Recent Folders") {
                    if model.settings.recentFolders.isEmpty {
                        Text("No recent folders")
                    } else {
                        ForEach(model.settings.recentFolders, id: \.self) { path in
                            Button(path) {
                                let url = URL(fileURLWithPath: path)
                                if FileManager.default.fileExists(atPath: path) {
                                    model.folder = url
                                    model.startScan()
                                }
                            }
                        }
                        Divider()
                        Button("Clear Recent Folders") { model.settings.clearRecentFolders() }
                    }
                }
                Divider()
                Button("Scan") { model.startScan() }
                    .keyboardShortcut("r")
                    .disabled(model.folder == nil || model.isScanning)
                Button("Rescan Everything (ignore cache)") { model.startScan(ignoreCache: true) }
                    .keyboardShortcut("r", modifiers: [.command, .shift])
                    .disabled(model.folder == nil || model.isScanning)
            }
            CommandGroup(after: .undoRedo) {
                Button("Undo Delete") { model.undoDelete() }
                    .keyboardShortcut("z")
                    .disabled(model.pendingDeletes.isEmpty)
            }
            CommandMenu("View") {
                ForEach(Array(AppModel.Mode.allCases.enumerated()), id: \.element) { i, m in
                    Button(m.title) { model.mode = m }
                        .keyboardShortcut(KeyEquivalent(Character("\(i + 1)")), modifiers: .command)
                }
                Divider()
                Button("Find Text in Photos…") { model.mode = .search }
                    .keyboardShortcut("f", modifiers: [.command, .shift])
                Button("Align on Object…") { model.mode = .align }
                    .keyboardShortcut("a", modifiers: [.command, .shift])
            }
        }

        Settings {
            SettingsView()
                .environment(model)
        }
    }
}
