// Renders an SVG to a PNG at an exact pixel size using the system WebKit, so no extra tools are needed.
// Usage: swift scripts/render-svg.swift <in.svg> <out.png> <width> <height> [opaque]
// "opaque" flattens onto black and drops the alpha channel (tvOS back layers and iOS icons must be opaque).
import AppKit
import WebKit

let args = CommandLine.arguments
guard args.count >= 5, let width = Int(args[3]), let height = Int(args[4]) else {
    FileHandle.standardError.write("usage: render-svg.swift in.svg out.png width height [opaque]\n".data(using: .utf8)!)
    exit(2)
}
let input = URL(fileURLWithPath: args[1])
let output = URL(fileURLWithPath: args[2])
let opaque = args.count > 5 && args[5] == "opaque"

@MainActor final class Renderer: NSObject, WKNavigationDelegate {
    let web: WKWebView
    let width: Int, height: Int
    init(width: Int, height: Int) {
        self.width = width
        self.height = height
        // Points == pixels: snapshot at scale 1 by asking for the exact pixel width.
        web = WKWebView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        web.setValue(false, forKey: "drawsBackground")
        super.init()
        web.navigationDelegate = self
    }

    func load(svg: String) {
        let html = """
        <!doctype html><html><head><style>
        html,body{margin:0;padding:0;background:transparent;overflow:hidden}
        svg{display:block;width:\(width)px;height:\(height)px}
        </style></head><body>\(svg)</body></html>
        """
        web.loadHTMLString(html, baseURL: nil)
    }

    nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        MainActor.assumeIsolated { self.snapshot() }
    }

    func snapshot() {
        let config = WKSnapshotConfiguration()
        config.rect = NSRect(x: 0, y: 0, width: width, height: height)
        config.snapshotWidth = NSNumber(value: width)
        // The snapshot is taken in points; keep the backing scale at 1 so the PNG is exactly width × height.
        config.afterScreenUpdates = true
        web.takeSnapshot(with: config) { image, error in
            guard let image, let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                FileHandle.standardError.write("snapshot failed: \(String(describing: error))\n".data(using: .utf8)!)
                exit(1)
            }
            write(cg, width: self.width, height: self.height)
            exit(0)
        }
    }
}

func write(_ source: CGImage, width: Int, height: Int) {
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let info: UInt32 = opaque ? CGImageAlphaInfo.noneSkipLast.rawValue : CGImageAlphaInfo.premultipliedLast.rawValue
    let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                        space: space, bitmapInfo: info)!
    if opaque {
        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    }
    ctx.interpolationQuality = .high
    ctx.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
    let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
    try! rep.representation(using: .png, properties: [:])!.write(to: output)
}

let svg = try String(contentsOf: input, encoding: .utf8)
let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
let renderer = MainActor.assumeIsolated { Renderer(width: width, height: height) }
MainActor.assumeIsolated { renderer.load(svg: svg) }
app.run()
