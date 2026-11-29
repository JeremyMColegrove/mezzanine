import Foundation
import QuartzCore

/// Debug diagnostics for one moment of playback, written to a folder: the stats overlay, how the
/// video layer sits in the layer tree, the displays, and the engine's own log.
@MainActor
enum PlayerDiagnostics {
    /// Writes `report.txt`, `engine-log.txt` and `extraFiles` into a new folder under `base`.
    static func save(to base: URL, header: String, stats: [(label: String, value: String)], videoLayer: CALayer?,
                     engineLog: [String], extraFiles: [String: Data]) throws -> URL {
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let folder = base.appendingPathComponent(stamp, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var report = header + "\n\n"
        report += stats.map { "\($0.label): \($0.value)" }.joined(separator: "\n")
        if let videoLayer { report += layerReport(videoLayer) }
        report += DisplayDiagnostics.report()
        try Data(report.utf8).write(to: folder.appendingPathComponent("report.txt"))
        try Data(engineLog.joined(separator: "\n").utf8).write(to: folder.appendingPathComponent("engine-log.txt"))
        for (name, data) in extraFiles { try data.write(to: folder.appendingPathComponent(name)) }
        return folder
    }

    /// The video layer and what sits around it: layers above it or effects on its ancestors keep
    /// the system from showing it directly (it is composited instead, where frames can drop).
    static func layerReport(_ layer: CALayer) -> String {
        var report = "\n\nVideo layer: frame \(layer.frame) superlayer \(layer.superlayer != nil) hidden \(layer.isHidden) opacity \(layer.opacity)"
        if let metal = layer as? CAMetalLayer {
            report += " drawable \(metal.drawableSize) format \(metal.pixelFormat.rawValue)"
            #if os(macOS)
            report += " edr \(metal.wantsExtendedDynamicRangeContent)"
            #endif
            report += " colorspace \(metal.colorspace.flatMap { $0.name as String? } ?? "nil")"
        }
        report += " contentsScale \(layer.contentsScale)"
        report += "\nLayer tree (video first, then each ancestor; siblings drawn above it):"
        var current: CALayer = layer
        var depth = 0
        while depth < 30 {
            report += "\n  " + describe(current)
            guard let parent = current.superlayer else { break }
            let siblings = parent.sublayers ?? []
            if let index = siblings.firstIndex(where: { $0 === current }), index + 1 < siblings.count {
                for above in siblings[(index + 1)...] { report += "\n      above: " + describe(above) }
            }
            current = parent
            depth += 1
        }
        return report
    }

    /// One layer: type, frame, and whatever affects compositing.
    static func describe(_ layer: CALayer) -> String {
        var parts = ["\(type(of: layer))", "frame \(layer.frame)"]
        if layer.isHidden { parts.append("HIDDEN") }
        if layer.opacity < 1 { parts.append("opacity \(layer.opacity)") }
        if !layer.isOpaque, layer.backgroundColor != nil { parts.append("background \(layer.backgroundColor.map { "\($0.components ?? [])" } ?? "")") }
        if layer.masksToBounds { parts.append("masksToBounds") }
        if layer.cornerRadius > 0 { parts.append("cornerRadius \(layer.cornerRadius)") }
        if layer.mask != nil { parts.append("MASK") }
        if layer.shadowOpacity > 0 { parts.append("shadow") }
        if !CATransform3DIsIdentity(layer.transform) { parts.append("transform") }
        if layer.compositingFilter != nil { parts.append("compositingFilter \(String(describing: layer.compositingFilter!))") }
        #if os(macOS)
        if let filters = layer.filters, !filters.isEmpty { parts.append("filters \(filters.count)") }
        if let filters = layer.backgroundFilters, !filters.isEmpty { parts.append("backgroundFilters \(filters.count)") }
        #endif
        if layer.contents != nil { parts.append("has contents") }
        if let count = layer.sublayers?.count, count > 0 { parts.append("\(count) sublayers") }
        return parts.joined(separator: ", ")
    }
}
