import Foundation
import RawmanceCore

// The same executable doubles as the photo-analysis helper process (see AnalysisWorker):
// RAW decoding runs there, so a decoder crash can't take the app down.
if CommandLine.arguments.contains(AnalysisWorker.flag) {
    AnalysisWorker.runLoop()
}

if let exe = Bundle.main.executableURL {
    AnalysisWorkerPool.shared.executable = exe
}
AppPaths.importOldSettings()
RawmanceApp.main()
