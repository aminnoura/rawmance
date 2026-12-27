import Foundation

/// Runs photo decoding + on-device analysis in helper processes instead of inside the app.
///
/// Apple's RAW decoder (RawCamera, used by ImageIO) can crash when many RAW files are decoded at
/// once under memory pressure. In-process that takes the whole app down, which is what happened on
/// folders with tens of thousands of photos. In a helper process only the helper dies: the app
/// notices, starts a fresh helper, retries the photo once and carries on. Helpers are also
/// recycled every few hundred photos, so decoder caches and leaks can't build up over a long scan,
/// and the decoders' memory isn't counted against the app.
///
/// The helper is the app's own executable started with `AnalysisWorker.flag` (see the app's
/// main.swift). Without an executable (command-line tools, tests) analysis runs in-process.
public enum AnalysisWorker {
    public static let flag = "--analysis-worker"

    struct Request: Codable {
        /// "full" = complete `SceneAnalysis`, "sharpness" = only the blur score.
        var mode: String
        var path: String
    }

    struct Reply: Codable {
        var analysis: SceneAnalysis?
        var sharpness: Double?
        var people: PeopleAnalysis?
    }

    // NaN/∞ can turn up in analysis values; plain JSON would refuse them and lose the photo.
    static func makeEncoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.nonConformingFloatEncodingStrategy = .convertToString(positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
        return e
    }
    static func makeDecoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.nonConformingFloatDecodingStrategy = .convertFromString(positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
        return d
    }

    /// The helper's main loop: one JSON request per stdin line, one JSON reply per stdout line.
    public static func runLoop() -> Never {
        signal(SIGPIPE, SIG_IGN)
        let decoder = makeDecoder(), encoder = makeEncoder()
        while let line = readLine(strippingNewline: true) {
            autoreleasepool {
                var reply = Reply()
                if let req = try? decoder.decode(Request.self, from: Data(line.utf8)) {
                    let url = URL(fileURLWithPath: req.path)
                    if req.mode == "sharpness" {
                        reply.sharpness = BlurDetector.sharpness(of: url)
                    } else if req.mode == "people" {
                        reply.people = PeopleAnalyzer.analyze(url: url)
                    } else {
                        reply.analysis = SceneAnalyzer.analyze(url: url)
                    }
                }
                var out = (try? encoder.encode(reply)) ?? Data("{}".utf8)
                out.append(0x0A)
                writeAll(STDOUT_FILENO, out)
            }
        }
        exit(0)
    }

    @discardableResult
    static func writeAll(_ fd: Int32, _ data: Data) -> Bool {
        data.withUnsafeBytes { buf -> Bool in
            guard var p = buf.baseAddress else { return true }
            var left = buf.count
            while left > 0 {
                let n = Foundation.write(fd, p, left)
                if n < 0 { if errno == EINTR { continue }; return false }
                left -= n
                p = p.advanced(by: n)
            }
            return true
        }
    }
}

/// Pool of analysis helper processes. Thread-safe; calls block until the helper answers.
public final class AnalysisWorkerPool: @unchecked Sendable {
    public static let shared = AnalysisWorkerPool()

    /// Executable that understands `AnalysisWorker.flag`. nil = analyse in-process.
    public var executable: URL? {
        get { lock.withLock { _executable } }
        set { lock.withLock { _executable = newValue } }
    }
    /// A helper is replaced after this many photos (bounds decoder caches and leaks).
    public var photosPerWorker = 250
    /// A photo that takes longer than this is given up on (the helper is killed).
    public var timeout: TimeInterval = 180
    /// Idle helpers kept around for the next photo.
    public var maxIdle = 16

    private let lock = NSLock()
    private var _executable: URL?
    private var idle: [Worker] = []

    public init() {}

    /// Full on-device analysis of `url` (nil = unreadable).
    public func analyze(_ url: URL) -> SceneAnalysis? {
        guard executable != nil else { return autoreleasepool { SceneAnalyzer.analyze(url: url) } }
        return request(.init(mode: "full", path: url.path))?.analysis
    }

    /// Blur score only (nil = unreadable).
    public func sharpness(_ url: URL) -> Double? {
        guard executable != nil else { return autoreleasepool { BlurDetector.sharpness(of: url) } }
        return request(.init(mode: "sharpness", path: url.path))?.sharpness
    }

    /// People analysis only (nil = unreadable).
    public func people(_ url: URL) -> PeopleAnalysis? {
        guard executable != nil else { return autoreleasepool { PeopleAnalyzer.analyze(url: url) } }
        return request(.init(mode: "people", path: url.path))?.people
    }

    /// Stops every idle helper (busy ones stop when they finish).
    public func shutdown() {
        let all = lock.withLock { () -> [Worker] in let w = idle; idle.removeAll(); return w }
        all.forEach { $0.stop() }
    }

    private func request(_ req: AnalysisWorker.Request) -> AnalysisWorker.Reply? {
        guard let line = try? AnalysisWorker.makeEncoder().encode(req) else { return nil }
        // A helper that died on this photo (decoder crash) gets one retry in a fresh helper.
        for _ in 0..<2 {
            guard let worker = checkOut() else {
                // Couldn't start a helper at all: fall back to in-process analysis.
                return autoreleasepool {
                    let u = URL(fileURLWithPath: req.path)
                    return switch req.mode {
                    case "sharpness": AnalysisWorker.Reply(sharpness: BlurDetector.sharpness(of: u))
                    case "people": AnalysisWorker.Reply(people: PeopleAnalyzer.analyze(url: u))
                    default: AnalysisWorker.Reply(analysis: SceneAnalyzer.analyze(url: u))
                    }
                }
            }
            if let data = worker.send(line, timeout: timeout) {
                checkIn(worker)
                return try? AnalysisWorker.makeDecoder().decode(AnalysisWorker.Reply.self, from: data)
            }
            worker.stop()
        }
        return nil
    }

    private func checkOut() -> Worker? {
        let (reuse, exe) = lock.withLock { (idle.popLast(), _executable) }
        if let reuse { return reuse }
        guard let exe else { return nil }
        return Worker(executable: exe)
    }

    private func checkIn(_ w: Worker) {
        guard w.served < photosPerWorker, w.isRunning else { w.stop(); return }
        let keep = lock.withLock { () -> Bool in
            guard idle.count < maxIdle else { return false }
            idle.append(w)
            return true
        }
        if !keep { w.stop() }
    }

    final class Worker: @unchecked Sendable {
        private let process = Process()
        private let toWorker: Int32
        private let fromWorker: Int32
        private var buffer = Data()
        private(set) var served = 0

        init?(executable: URL) {
            let inPipe = Pipe(), outPipe = Pipe()
            process.executableURL = executable
            process.arguments = [AnalysisWorker.flag]
            process.standardInput = inPipe
            process.standardOutput = outPipe
            process.standardError = FileHandle.nullDevice
            do { try process.run() } catch { return nil }
            toWorker = inPipe.fileHandleForWriting.fileDescriptor
            fromWorker = outPipe.fileHandleForReading.fileDescriptor
            // Writing to a helper that just crashed must not kill the app with SIGPIPE.
            _ = fcntl(toWorker, F_SETNOSIGPIPE, 1)
            // Keep the pipes' file handles alive (they own the descriptors).
            pipes = (inPipe, outPipe)
        }
        private var pipes: (Pipe, Pipe)?

        var isRunning: Bool { process.isRunning }

        /// Sends one request line and waits for one reply line. nil = the helper died or hung.
        func send(_ line: Data, timeout: TimeInterval) -> Data? {
            served += 1
            var msg = line
            msg.append(0x0A)
            guard AnalysisWorker.writeAll(toWorker, msg) else { return nil }
            let proc = process
            let watchdog = DispatchWorkItem { if proc.isRunning { proc.terminate() } }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: watchdog)
            defer { watchdog.cancel() }
            var chunk = [UInt8](repeating: 0, count: 64 * 1024)
            while true {
                if let nl = buffer.firstIndex(of: 0x0A) {
                    let reply = buffer[buffer.startIndex..<nl]
                    buffer = Data(buffer[buffer.index(after: nl)...])
                    return Data(reply)
                }
                let n = chunk.withUnsafeMutableBytes { read(fromWorker, $0.baseAddress, $0.count) }
                if n < 0, errno == EINTR { continue }
                guard n > 0 else { return nil } // EOF: crashed, killed by the watchdog, or exited
                buffer.append(contentsOf: chunk[0..<n])
            }
        }

        func stop() {
            if let (inPipe, _) = pipes { try? inPipe.fileHandleForWriting.close() } // helper exits on EOF
            if process.isRunning { process.terminate() }
            process.waitUntilExit()
            pipes = nil
        }
    }
}
