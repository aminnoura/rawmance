import Foundation
import CoreGraphics
import CoreText
import ImageIO

/// Contact sheet (PDF) and simple web gallery (HTML) of edited photos.
public enum ContactSheet {
    public struct Item: Sendable {
        public var image: URL
        public var caption: String
        public var scene: String
        public var rating: Int?
        public var exifSummary: String
        public init(image: URL, caption: String, scene: String = "", rating: Int? = nil, exifSummary: String = "") {
            self.image = image
            self.caption = caption
            self.scene = scene
            self.rating = rating
            self.exifSummary = exifSummary
        }
    }

    public struct PDFOptions: Sendable {
        public var columns: Int = 4
        public var darkTheme: Bool = false
        public var includeEXIF: Bool = true
        public init(columns: Int = 4, darkTheme: Bool = false, includeEXIF: Bool = true) {
            self.columns = columns
            self.darkTheme = darkTheme
            self.includeEXIF = includeEXIF
        }
    }

    /// A4 landscape pages, `columns` photos per row, with captions. Returns the page count.
    @discardableResult
    public static func writePDF(_ items: [Item], title: String, columns: Int = 4,
                                options: PDFOptions? = nil, to url: URL) throws -> Int {
        let opts = options ?? PDFOptions(columns: columns)
        var box = CGRect(x: 0, y: 0, width: 842, height: 595)
        guard let ctx = CGContext(url as CFURL, mediaBox: &box, nil) else { throw CocoaError(.fileWriteUnknown) }
        let margin: CGFloat = 28, gap: CGFloat = 12, header: CGFloat = 30
        let captionH: CGFloat = opts.includeEXIF ? 24 : 14
        let cols = max(1, min(8, opts.columns))
        let cellW = (box.width - margin * 2 - gap * CGFloat(cols - 1)) / CGFloat(cols)
        let cellH = cellW * 2 / 3 + captionH
        let rows = max(1, Int((box.height - margin * 2 - header + gap) / (cellH + gap)))
        let perPage = rows * cols
        let pages = max(1, (items.count + perPage - 1) / perPage)
        let bgGray: CGFloat = opts.darkTheme ? 0.08 : 1.0
        let cardGray: CGFloat = opts.darkTheme ? 0.16 : 0.93
        let textGray: CGFloat = opts.darkTheme ? 0.90 : 0.15
        let subTextGray: CGFloat = opts.darkTheme ? 0.62 : 0.42
        for p in 0..<pages {
            ctx.beginPDFPage(nil)
            ctx.setFillColor(CGColor(gray: bgGray, alpha: 1)); ctx.fill(box)
            draw("\(title)   ·   \(items.count) photos   ·   page \(p + 1) of \(pages)",
                 at: CGPoint(x: margin, y: box.height - margin - 14), size: 12, gray: textGray, in: ctx)
            for (k, item) in items[(p * perPage)..<min((p + 1) * perPage, items.count)].enumerated() {
                let c = k % cols, r = k / cols
                let x = margin + CGFloat(c) * (cellW + gap)
                let top = box.height - margin - header - CGFloat(r) * (cellH + gap)
                let frame = CGRect(x: x, y: top - cellH + captionH, width: cellW, height: cellH - captionH)
                ctx.setFillColor(CGColor(gray: cardGray, alpha: 1)); ctx.fill(frame)
                if let img = ImageLoader.thumbnail(url: item.image, maxPixel: 900) {
                    let s = min(frame.width / CGFloat(img.width), frame.height / CGFloat(img.height))
                    let w = CGFloat(img.width) * s, h = CGFloat(img.height) * s
                    ctx.draw(img, in: CGRect(x: frame.midX - w / 2, y: frame.midY - h / 2, width: w, height: h))
                }
                let captionY = opts.includeEXIF && !item.exifSummary.isEmpty ? top - cellH + 13 : top - cellH + 3
                draw(item.caption, at: CGPoint(x: x, y: captionY), size: 7.5, gray: textGray, in: ctx, maxWidth: cellW)
                if opts.includeEXIF, !item.exifSummary.isEmpty {
                    draw(item.exifSummary, at: CGPoint(x: x, y: top - cellH + 3), size: 6.5, gray: subTextGray, in: ctx, maxWidth: cellW)
                }
            }
            ctx.endPDFPage()
        }
        ctx.closePDF()
        return pages
    }

    /// Computes a clean relative URL string from `baseDir` to `fileURL`, or falls back to `fileURL.absoluteString`
    /// without double-percent-encoding.
    public static func relativeHref(from baseDir: URL, to fileURL: URL) -> String {
        let baseComps = baseDir.standardizedFileURL.pathComponents
        let fileComps = fileURL.standardizedFileURL.pathComponents
        var common = 0
        while common < min(baseComps.count, fileComps.count), baseComps[common] == fileComps[common] {
            common += 1
        }
        if common > 1 {
            let up = Array(repeating: "..", count: baseComps.count - common)
            let down = fileComps[common...].map {
                $0.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? $0
            }
            return (up + down).joined(separator: "/")
        }
        return fileURL.absoluteString
    }

    /// Writes an interactive HTML gallery to `outputFile` (or `index.html` inside `folder`).
    public static func writeHTML(_ items: [Item], title: String, in folder: URL, outputFile: URL? = nil) throws -> URL {
        func esc(_ s: String) -> String {
            s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
        }
        let out = outputFile ?? folder.appendingPathComponent("index.html")
        let baseDir = out.deletingLastPathComponent()
        let scenes = Array(Set(items.map(\.scene).filter { !$0.isEmpty })).sorted()
        let cells = items.enumerated().map { idx, item -> String in
            let href = relativeHref(from: baseDir, to: item.image)
            let sceneAttr = esc(item.scene)
            let ratingAttr = item.rating ?? 0
            let meta = item.exifSummary.isEmpty ? "" : "<div class=\"meta\">\(esc(item.exifSummary))</div>"
            return """
            <figure data-idx="\(idx)" data-scene="\(sceneAttr)" data-rating="\(ratingAttr)" data-caption="\(esc(item.caption).lowercased())">
              <a href="\(href)" onclick="openLightbox(\(idx)); return false;">
                <img loading="lazy" src="\(href)" alt="\(esc(item.caption))">
              </a>
              <figcaption>\(esc(item.caption))</figcaption>
              \(meta)
            </figure>
            """
        }
        let sceneButtons = scenes.map { s in
            "<button class=\"pill\" onclick=\"setScene('\(esc(s))', this)\">\(esc(s))</button>"
        }.joined(separator: "\n")

        let html = """
        <!doctype html>
        <html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
        <title>\(esc(title))</title>
        <style>
        :root { color-scheme: light dark; --bg: #111; --fg: #eee; --card: #1d1d1f; --muted: #999; --accent: #3b82f6; }
        body.light { --bg: #f5f5f7; --fg: #111; --card: #fff; --muted: #666; }
        body { margin: 0; padding: 24px 16px; font: 14px -apple-system, system-ui, sans-serif; background: var(--bg); color: var(--fg); transition: background .2s; }
        header { display: flex; flex-wrap: wrap; align-items: center; gap: 12px; margin-bottom: 18px; }
        h1 { font-weight: 600; font-size: 20px; margin: 0; margin-right: auto; }
        input[type="search"] { padding: 6px 10px; border-radius: 6px; border: 1px solid #444; background: var(--card); color: var(--fg); }
        .pills { display: flex; flex-wrap: wrap; gap: 6px; margin-bottom: 16px; }
        .pill { padding: 5px 11px; border-radius: 99px; border: 1px solid #444; background: var(--card); color: var(--fg); cursor: pointer; font-size: 12px; }
        .pill.active { background: var(--accent); border-color: var(--accent); color: #fff; }
        main { display: grid; grid-template-columns: repeat(auto-fill, minmax(260px, 1fr)); gap: 14px; }
        figure { margin: 0; background: var(--card); padding: 8px; border-radius: 8px; }
        img { width: 100%; aspect-ratio: 3 / 2; object-fit: cover; border-radius: 5px; display: block; background: #222; }
        figcaption { margin-top: 6px; color: var(--fg); font-size: 12px; font-weight: 500; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
        .meta { margin-top: 2px; color: var(--muted); font-size: 11px; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
        #lightbox { display: none; position: fixed; inset: 0; background: rgba(0,0,0,0.92); z-index: 100; align-items: center; justify-content: center; flex-direction: column; padding: 20px; }
        #lightbox.open { display: flex; }
        #lightbox img { max-width: 92vw; max-height: 82vh; width: auto; height: auto; aspect-ratio: auto; object-fit: contain; background: transparent; }
        #lb-caption { margin-top: 12px; color: #eee; font-size: 14px; }
        #lb-close { position: absolute; top: 16px; right: 22px; font-size: 26px; color: #fff; background: none; border: none; cursor: pointer; }
        </style></head>
        <body>
        <header>
          <h1>\(esc(title)) <span style="font-weight:normal;font-size:14px;color:var(--muted)">(\(items.count))</span></h1>
          <input type="search" id="q" placeholder="Filter photos…" oninput="filterGallery()">
          <button class="pill" onclick="document.body.classList.toggle('light')">Theme</button>
        </header>
        <div class="pills">
          <button class="pill active" onclick="setScene('', this)">All</button>
          \(sceneButtons)
        </div>
        <main id="grid">
        \(cells.joined(separator: "\n"))
        </main>
        <div id="lightbox" onclick="closeLightbox()">
          <button id="lb-close">&times;</button>
          <img id="lb-img" src="" alt="">
          <div id="lb-caption"></div>
        </div>
        <script>
        let currentScene = '', currentIdx = 0;
        const figs = Array.from(document.querySelectorAll('#grid figure'));
        function setScene(s, btn) {
          currentScene = s;
          document.querySelectorAll('.pills .pill').forEach(b => b.classList.remove('active'));
          btn.classList.add('active');
          filterGallery();
        }
        function filterGallery() {
          const q = document.getElementById('q').value.toLowerCase();
          figs.forEach(f => {
            const matchScene = !currentScene || f.dataset.scene === currentScene;
            const matchQ = !q || f.dataset.caption.includes(q) || (f.dataset.scene || '').toLowerCase().includes(q);
            f.style.display = (matchScene && matchQ) ? '' : 'none';
          });
        }
        function openLightbox(i) {
          currentIdx = i;
          const f = figs[i]; if (!f) return;
          document.getElementById('lb-img').src = f.querySelector('a').getAttribute('href');
          document.getElementById('lb-caption').textContent = f.querySelector('figcaption').textContent;
          document.getElementById('lightbox').classList.add('open');
        }
        function closeLightbox() { document.getElementById('lightbox').classList.remove('open'); }
        window.addEventListener('keydown', e => {
          if (!document.getElementById('lightbox').classList.contains('open')) return;
          if (e.key === 'Escape') closeLightbox();
          if (e.key === 'ArrowRight' && currentIdx < figs.length - 1) openLightbox(currentIdx + 1);
          if (e.key === 'ArrowLeft' && currentIdx > 0) openLightbox(currentIdx - 1);
        });
        </script>
        </body></html>
        """
        try html.write(to: out, atomically: true, encoding: .utf8)
        return out
    }

    static func draw(_ text: String, at point: CGPoint, size: CGFloat, gray: CGFloat = 0.15, in ctx: CGContext, maxWidth: CGFloat? = nil) {
        let font = CTFontCreateWithName("Helvetica Neue" as CFString, size, nil)
        var s = text
        func line(_ t: String) -> CTLine {
            CTLineCreateWithAttributedString(NSAttributedString(string: t, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: gray, alpha: 1)]))
        }
        var l = line(s)
        if let maxWidth {
            while s.count > 3, CTLineGetTypographicBounds(l, nil, nil, nil) > maxWidth {
                s = String(s.dropLast(2)); l = line(s + "…")
            }
        }
        ctx.textPosition = point
        CTLineDraw(l, ctx)
    }
}
