import SwiftUI
import AppKit

// Renders AppLogo into an .iconset (used by make-icon.sh). Compiled together with AppLogo.swift.
@main
struct IconGen {
    @MainActor static func main() throws {
        let out = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        for (pt, scale) in [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)] {
            let px = CGFloat(pt * scale)
            // macOS icon grid: the tile is ~80 % of the canvas, leaving room for the shadow.
            let view = AppLogo(size: px * 0.8).frame(width: px, height: px)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 1
            guard let cg = renderer.cgImage else { throw CocoaError(.fileWriteUnknown) }
            let rep = NSBitmapImageRep(cgImage: cg)
            let name = scale == 1 ? "icon_\(pt)x\(pt).png" : "icon_\(pt)x\(pt)@2x.png"
            try rep.representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent(name))
        }
    }
}
