import SwiftUI
import AppKit
import RawmanceCore

/// The Align tab: one object (e.g. the ball) boxed in one photo, found in the others on this Mac,
/// and every photo cropped so the object sits on the same spot, for slides and a slideshow video.
@MainActor @Observable
final class AlignModel {
    static let shared = AlignModel()

    private(set) var session: AlignSession?
    private(set) var folder: URL?
    /// Built from `session.references` (in the background).
    private(set) var references: [ObjectReference] = []
    private(set) var buildingReferences = false

    private(set) var isFinding = false
    /// The running task measures saved boxes again (not a search).
    private(set) var isMeasuring = false
    private(set) var findDone = 0
    private(set) var findTotal = 0
    private var findTask: Task<Void, Never>?

    private(set) var isExporting = false
    private(set) var exportDone = 0
    private(set) var exportTotal = 0
    private var exportTask: Task<Void, Never>?
    var message: String?

    private var saveTask: Task<Void, Never>?
    /// Fixes kept as extra references (the user's own box always stays first).
    static let maxReferences = 12

    var hasObject: Bool { !(session?.references.isEmpty ?? true) }
    /// The object has a round outline (a ball): its size and position are measured exactly.
    var isRound: Bool { (references.first?.roundness ?? 0) >= ObjectFinder.roundAccept }

    // MARK: Session

    /// Restores the saved session of `folder` (or starts empty).
    func open(folder: URL?) {
        guard folder != self.folder else { return }
        stopFinding(); cancelExport()
        flushSave()
        self.folder = folder
        references = []
        session = folder.map { AlignStore.shared.load(folder: $0) ?? AlignSession(folder: $0.path) }
        // The ball always keeps one size (older sessions could keep the framing instead).
        session?.useSameObjectSize()
        rebuildReferences()
        fillInPixelSizes()
    }

    /// Sessions saved before photo sizes were kept: read them (headers only) in the background.
    private func fillInPixelSizes() {
        guard let s = session else { return }
        let missing = s.photos.filter { $0.value.pixels == nil && $0.value.box != nil }.map(\.key)
        guard !missing.isEmpty else { return }
        let folder = s.folder
        Task {
            let sizes = await Task.detached(priority: .utility) {
                missing.compactMap { p in ImageLoader.nativeLongEdge(URL(fileURLWithPath: p)).map { (p, $0) } }
            }.value
            guard self.session?.folder == folder else { return }
            self.update { x in for (p, n) in sizes { x.photos[p]?.pixels = n } }
        }
    }

    /// Sessions whose ball boxes were measured by an older version: measure every box again by the
    /// ball's outline (exact size and centre), in the background.
    private func remeasureIfOld() {
        guard let s = session, (s.measureVersion ?? 0) < AlignSession.currentMeasureVersion, !isFinding else { return }
        guard isRound else { update { $0.measureVersion = AlignSession.currentMeasureVersion }; return }
        let refPath = s.references.first?.path
        let todo: [(path: String, box: CGRect, manual: Bool)] = s.photos.compactMap { p, st in
            guard !st.excluded, p != refPath else { return nil }
            if let m = st.manual { return (p, m, true) }
            if let d = st.detection { return (p, d.box, false) }
            return nil
        }
        let folder = s.folder
        isFinding = true; isMeasuring = true; findDone = 0; findTotal = todo.count
        findTask = Task { [weak self] in
            await withTaskGroup(of: (Int, CGRect?).self) { group in
                var next = 0
                func start() {
                    guard next < todo.count else { return }
                    let i = next, t = todo[next]; next += 1
                    group.addTask(priority: .utility) {
                        (i, Task.isCancelled ? nil : ObjectFinder.measureRound(in: URL(fileURLWithPath: t.path), near: t.box))
                    }
                }
                for _ in 0..<4 { start() }
                var pending: [(Int, CGRect?)] = []
                while let (i, b) = await group.next() {
                    guard let self, !Task.isCancelled, self.session?.folder == folder else { group.cancelAll(); break }
                    pending.append((i, b))
                    self.findDone += 1
                    if pending.count >= 40 || self.findDone == todo.count {
                        let batch = pending; pending = []
                        self.update { x in
                            for (i, b) in batch {
                                let t = todo[i]
                                if let b {
                                    if t.manual { x.photos[t.path]?.manual = b } else { x.photos[t.path]?.detection?.box = b }
                                } else if !t.manual, let c = x.photos[t.path]?.detection?.confidence {
                                    // No clear ball there: check it.
                                    x.photos[t.path]?.detection?.confidence = min(c, ObjectFinder.unsureBelow * 0.9)
                                }
                            }
                        }
                    }
                    start()
                }
            }
            guard let self else { return }
            if !Task.isCancelled, self.session?.folder == folder {
                self.update { $0.measureVersion = AlignSession.currentMeasureVersion }
            }
            self.isFinding = false; self.isMeasuring = false
            self.flushSave()
        }
    }

    func startOver() {
        guard let folder else { return }
        stopFinding()
        AlignStore.shared.delete(folder: folder)
        session = AlignSession(folder: folder.path)
        references = []
    }

    private func rebuildReferences() {
        guard let specs = session?.references, !specs.isEmpty else { references = []; return }
        buildingReferences = true
        Task {
            let built = await Task.detached(priority: .userInitiated) {
                specs.compactMap { ObjectReference(url: $0.url, box: $0.box) }
            }.value
            guard self.session?.references == specs else { return }
            self.references = built
            self.buildingReferences = false
            self.remeasureIfOld()
        }
    }

    /// Mutates the session and saves it shortly after (sliders change it many times a second).
    func update(_ change: (inout AlignSession) -> Void) {
        guard session != nil else { return }
        change(&session!)   // in place: no copy of every photo's state per result
        scheduleSave()
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 600_000_000)
            guard !Task.isCancelled else { return }
            self?.flushSave()
        }
    }

    func flushSave() {
        saveTask?.cancel(); saveTask = nil
        if let session { AlignStore.shared.save(session) }
    }

    // MARK: The object

    /// Starts over with `box` in `url` as the object to follow.
    func setObject(url: URL, box: CGRect) {
        guard let folder else { return }
        stopFinding()
        Task {
            let ref = await Task.detached(priority: .userInitiated) { ObjectReference(url: url, box: box) }.value
            guard let ref else { self.message = "Couldn't read \(url.lastPathComponent)."; return }
            var s = self.session ?? AlignSession(folder: folder.path)
            let excluded = s.photos.filter(\.value.excluded).keys
            s.references = [AlignReferenceSpec(path: url.path, box: box)]
            s.photos = [:]
            s.measureVersion = AlignSession.currentMeasureVersion
            for p in excluded { if let st = AlignStore.newState(URL(fileURLWithPath: p)) { s.photos[p] = st; s.photos[p]?.excluded = true } }
            if var st = AlignStore.newState(url) {
                st.aspect = ref.aspect; st.searched = true; st.manual = box
                s.photos[url.path] = st
            }
            s.useSameObjectSize()
            self.session = s
            self.references = [ref]
            self.flushSave()
        }
    }

    /// The user boxed the object in `url` by hand (or confirmed the detection with `box`). It is
    /// also learned as another view of the object, so later searches find it better.
    func setManual(_ url: URL, box: CGRect, learn: Bool = true) {
        update { s in
            var st = s.photos[url.path] ?? AlignStore.newState(url) ?? AlignPhotoState(size: 0, modified: 0)
            st.manual = box; st.searched = true; st.excluded = false
            s.photos[url.path] = st
        }
        // Learn it (or update what was learned from this photo); the object's own photo stays as it is.
        guard learn, let session, session.references.first?.path != url.path else { return }
        let spec = AlignReferenceSpec(path: url.path, box: box)
        Task {
            let ref = await Task.detached(priority: .userInitiated) { ObjectReference(url: url, box: box) }.value
            // Still fixed by hand (not cleared or replaced by a new object meanwhile)?
            guard let ref, self.session?.photos[url.path]?.manual != nil,
                  self.session?.references.first.map({ $0.path != url.path }) ?? false else { return }
            if self.session?.photos[url.path]?.aspect == 0 { self.update { $0.photos[url.path]?.aspect = ref.aspect } }
            self.update { s in
                s.references.removeAll { $0.path == spec.path }
                s.references.append(spec)
                if s.references.count > Self.maxReferences { s.references.remove(at: 1) }
            }
            self.references.removeAll { $0.url == url }
            self.references.append(ref)
            if self.references.count > Self.maxReferences { self.references.remove(at: 1) }
        }
    }

    func confirm(_ url: URL) {
        guard let box = session?.photos[url.path]?.detection?.box else { return }
        setManual(url, box: box)
    }

    func clearFix(_ url: URL) {
        // The object's own photo keeps the box it was chosen with.
        if let first = session?.references.first, first.path == url.path {
            update { $0.photos[url.path]?.manual = first.box }
            return
        }
        update { s in
            s.photos[url.path]?.manual = nil
            s.references.removeAll { $0.path == url.path }
        }
        let first = references.first
        references.removeAll { $0.url == url && $0 !== first }
    }

    func setExcluded(_ urls: [URL], _ on: Bool) {
        update { s in
            for u in urls {
                if s.photos[u.path] == nil, let st = AlignStore.newState(u) { s.photos[u.path] = st }
                s.photos[u.path]?.excluded = on
            }
        }
    }

    func setIncludeAnyway(_ url: URL, _ on: Bool) {
        update { $0.photos[url.path]?.includeAnyway = on }
    }

    // MARK: Finding

    /// Looks for the object in `photos` (in shot order). `redo` also looks again at photos already
    /// searched (not the ones fixed by hand).
    func find(in photos: [ShotPhoto], width: Int, redo: Bool) {
        guard !references.isEmpty, session != nil else { return }
        stopFinding()
        let todo = photos.filter { p in
            guard let st = session?.photos[p.url.path] else { return true }
            return !st.excluded && st.manual == nil && (redo || !st.searched)
        }
        findTotal = todo.count; findDone = 0
        guard !todo.isEmpty else { return }
        isFinding = true
        let refs = references
        // Burst neighbour: the shot just before, if taken within 1.5 s.
        var previous: [URL: URL] = [:]
        for (a, b) in zip(photos, photos.dropFirst()) {
            if let ta = a.date, let tb = b.date, tb - ta >= 0, tb - ta < 1.5 { previous[b.url] = a.url }
        }
        // Where the object is already known, to guide the search in the next burst shot.
        var known: [URL: CGRect] = [:]
        for p in photos { if let c = knownBox(p.url) { known[p.url] = c } }
        findTask = Task { [weak self] in
            await withTaskGroup(of: (URL, ObjectFinder.Result?).self) { group in
                var next = 0
                func start() {
                    guard next < todo.count else { return }
                    let u = todo[next].url; next += 1
                    let prior = previous[u].flatMap { known[$0] }
                    group.addTask(priority: .userInitiated) {
                        (u, Task.isCancelled ? nil : ObjectFinder.find(in: u, references: refs, prior: prior))
                    }
                }
                for _ in 0..<max(1, width) { start() }
                while let (u, r) = await group.next() {
                    guard let self, !Task.isCancelled else { group.cancelAll(); break }
                    self.store(u, r)
                    if let d = r?.detection, d.confidence >= ObjectFinder.unsureBelow {
                        known[u] = d.box
                    }
                    self.findDone += 1
                    start()
                }
            }
            self?.isFinding = false
            self?.flushSave()
        }
    }

    private func knownBox(_ url: URL) -> CGRect? {
        guard let st = session?.photos[url.path] else { return nil }
        if let m = st.manual { return m }
        guard let d = st.detection, d.confidence >= ObjectFinder.unsureBelow else { return nil }
        return d.box
    }

    private func store(_ url: URL, _ r: ObjectFinder.Result?) {
        update { s in
            var st = s.photos[url.path] ?? AlignStore.newState(url) ?? AlignPhotoState(size: 0, modified: 0)
            st.searched = true
            if let r {
                st.aspect = r.aspect; st.detection = r.detection
                if let n = r.nativeLong { st.pixels = n }
            } else { st.detection = nil }
            s.photos[url.path] = st
        }
    }

    func stopFinding() {
        findTask?.cancel(); findTask = nil
        isFinding = false; isMeasuring = false
    }

    // MARK: Export

    /// Photos that become slides, in shot order, with their crops.
    func slides(_ photos: [ShotPhoto]) -> [(url: URL, crop: CGRect)] {
        guard let session else { return [] }
        return photos.compactMap { p in
            let (st, crop) = session.status(p.url.path)
            guard st == .ready, let crop else { return nil }
            return (p.url, crop)
        }
    }

    func export(_ photos: [ShotPhoto], to folder: URL, parallel: Int) {
        guard let session else { return }
        let slides = slides(photos)
        guard !slides.isEmpty else { return }
        let size = session.settings.outputSize(photoAspect: session.referenceAspect)
        var o = AlignExporter.Options(width: size.width, height: size.height)
        o.jpeg = session.exportJPEG
        o.movieName = session.exportMovie ? "Aligned slideshow" : nil
        o.secondsPerSlide = session.secondsPerSlide
        o.crossfade = session.crossfade
        let applyEdits = session.applyEdits
        // A ball is measured again in every full-size slide and pinned to the spot and size.
        let lock = isRound ? AlignExporter.Lock(settings: session.settings) : nil
        // Found (not hand-set) balls that can't be pinned exactly are left out.
        let manual = Set(slides.filter { session.photos[$0.url.path]?.manual != nil }.map(\.url))
        isExporting = true; exportDone = 0; exportTotal = slides.count
        exportTask = Task { [weak self] in
            let items = slides.map { slide -> AlignExporter.Item in
                var l = lock
                l?.required = !manual.contains(slide.url)
                return AlignExporter.Item(url: slide.url, crop: slide.crop,
                                          recipe: AlignExporter.recipe(for: slide.url, applyEdits: applyEdits), lock: l)
            }
            do {
                let summary = try await AlignExporter.export(items, to: folder, options: o, parallel: parallel) { done, _ in
                    Task { @MainActor in self?.exportDone = done }
                }
                var msg = "Exported \(summary.written) slide\(summary.written == 1 ? "" : "s")"
                if summary.movie != nil { msg += o.jpeg ? " and the slideshow video" : " into the slideshow video" }
                if !summary.failed.isEmpty { msg += ". Couldn't render: " + summary.failed.prefix(5).joined(separator: ", ") }
                if !summary.unpinned.isEmpty {
                    let n = summary.unpinned.count
                    msg += ". \(n) photo\(n == 1 ? " was" : "s were") left out because the ball couldn't be pinned exactly there (wrong object, hidden or blurred); they are now under Not sure: check them"
                    self?.markUnsure(summary.unpinned)
                }
                self?.message = msg + "."
                NSWorkspace.shared.activateFileViewerSelecting([summary.movie ?? folder])
            } catch is CancellationError {
                self?.message = "Export stopped."
            } catch {
                self?.message = "Export failed: \(error.localizedDescription)"
            }
            self?.isExporting = false
        }
    }

    /// Found boxes that turned out wrong: back to "not sure" so they are checked.
    private func markUnsure(_ urls: [URL]) {
        update { s in
            for u in urls where s.photos[u.path]?.manual == nil {
                if let c = s.photos[u.path]?.detection?.confidence {
                    s.photos[u.path]?.detection?.confidence = min(c, ObjectFinder.unsureBelow * 0.9)
                }
            }
        }
    }

    func cancelExport() {
        exportTask?.cancel(); exportTask = nil
        isExporting = false
    }
}

/// A photo of the folder with its capture time (for shot order and bursts).
struct ShotPhoto: Hashable {
    let url: URL
    let date: Double?
}
