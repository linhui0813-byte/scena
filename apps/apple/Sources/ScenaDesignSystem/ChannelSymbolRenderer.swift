import AppKit
import CoreGraphics
import Foundation
import Observation
import SwiftUI

public enum ChannelSVGLineCap: String, Sendable, Equatable {
    case butt
    case round
    case square

    var cgValue: CGLineCap {
        switch self {
        case .butt: return .butt
        case .round: return .round
        case .square: return .square
        }
    }
}

public enum ChannelSVGLineJoin: String, Sendable, Equatable {
    case miter
    case round
    case bevel

    var cgValue: CGLineJoin {
        switch self {
        case .miter: return .miter
        case .round: return .round
        case .bevel: return .bevel
        }
    }
}

public enum ChannelSVGSegment: Sendable, Equatable {
    case move(CGPoint)
    case line(CGPoint)
    case quadCurve(to: CGPoint, control: CGPoint)
    case cubicCurve(to: CGPoint, control1: CGPoint, control2: CGPoint)
    case close
}

public struct ChannelSVGAffine: Sendable, Equatable {
    public var a: CGFloat
    public var b: CGFloat
    public var c: CGFloat
    public var d: CGFloat
    public var tx: CGFloat
    public var ty: CGFloat

    public static let identity = ChannelSVGAffine(a: 1, b: 0, c: 0, d: 1, tx: 0, ty: 0)

    public init(a: CGFloat, b: CGFloat, c: CGFloat, d: CGFloat, tx: CGFloat, ty: CGFloat) {
        self.a = a
        self.b = b
        self.c = c
        self.d = d
        self.tx = tx
        self.ty = ty
    }

    public var cgTransform: CGAffineTransform {
        CGAffineTransform(a: a, b: b, c: c, d: d, tx: tx, ty: ty)
    }

    public func concatenating(_ next: ChannelSVGAffine) -> ChannelSVGAffine {
        // SVG applies right-hand transform first: self * next
        let result = next.cgTransform.concatenating(cgTransform)
        return ChannelSVGAffine(a: result.a, b: result.b, c: result.c, d: result.d, tx: result.tx, ty: result.ty)
    }

    public var averageScale: CGFloat {
        let sx = hypot(a, b)
        let sy = hypot(c, d)
        return max(0.001, (sx + sy) * 0.5)
    }
}

public struct ChannelSVGPrimitive: Sendable, Equatable, Identifiable {
    public let id: Int
    public let segments: [ChannelSVGSegment]
    public let fillEnabled: Bool
    public let evenOddFill: Bool
    public let strokeEnabled: Bool
    public let lineWidth: CGFloat
    public let lineCap: ChannelSVGLineCap
    public let lineJoin: ChannelSVGLineJoin
    public let transform: ChannelSVGAffine

    public init(
        id: Int,
        segments: [ChannelSVGSegment],
        fillEnabled: Bool,
        evenOddFill: Bool = false,
        strokeEnabled: Bool,
        lineWidth: CGFloat = 1.7,
        lineCap: ChannelSVGLineCap = .round,
        lineJoin: ChannelSVGLineJoin = .round,
        transform: ChannelSVGAffine = .identity
    ) {
        self.id = id
        self.segments = segments
        self.fillEnabled = fillEnabled
        self.evenOddFill = evenOddFill
        self.strokeEnabled = strokeEnabled
        self.lineWidth = lineWidth
        self.lineCap = lineCap
        self.lineJoin = lineJoin
        self.transform = transform
    }

    public func makePath(in rect: CGRect, viewBox: CGRect) -> Path {
        guard viewBox.width > 0, viewBox.height > 0, rect.width > 0, rect.height > 0 else {
            return Path()
        }
        var path = Path()
        for segment in segments {
            switch segment {
            case .move(let pt):
                path.move(to: pt)
            case .line(let pt):
                path.addLine(to: pt)
            case .quadCurve(let to, let control):
                path.addQuadCurve(to: to, control: control)
            case .cubicCurve(let to, let control1, let control2):
                path.addCurve(to: to, control1: control1, control2: control2)
            case .close:
                path.closeSubpath()
            }
        }

        let scale = min(rect.width / viewBox.width, rect.height / viewBox.height)
        let scaledW = viewBox.width * scale
        let scaledH = viewBox.height * scale
        let offsetX = rect.minX + (rect.width - scaledW) * 0.5
        let offsetY = rect.minY + (rect.height - scaledH) * 0.5

        let fitTransform = CGAffineTransform(translationX: -viewBox.minX, y: -viewBox.minY)
            .concatenating(CGAffineTransform(scaleX: scale, y: scale))
            .concatenating(CGAffineTransform(translationX: offsetX, y: offsetY))

        let combined = transform.cgTransform.concatenating(fitTransform)
        return path.applying(combined)
    }

    public func effectiveLineWidth(in rect: CGRect, viewBox: CGRect) -> CGFloat {
        guard viewBox.width > 0, viewBox.height > 0 else { return lineWidth }
        let scale = min(rect.width / viewBox.width, rect.height / viewBox.height)
        return lineWidth * transform.averageScale * scale
    }
}

public struct ChannelSVGDocument: Sendable, Equatable {
    public let viewBox: CGRect
    public let primitives: [ChannelSVGPrimitive]

    public init(viewBox: CGRect, primitives: [ChannelSVGPrimitive]) {
        self.viewBox = viewBox
        self.primitives = primitives
    }

    /// Computes the union bounding box in `viewBox` coordinates (including stroke half-width).
    public func boundingBox() -> CGRect {
        var union = CGRect.null
        for primitive in primitives {
            let p = primitive.makePath(in: viewBox, viewBox: viewBox)
            let box = p.boundingRect
            guard !box.isNull,
                  box.width >= 0, box.height >= 0,
                  box.minX.isFinite, box.minY.isFinite, box.maxX.isFinite, box.maxY.isFinite else {
                continue
            }
            let expand = primitive.strokeEnabled ? (primitive.lineWidth * primitive.transform.averageScale * 0.5) : 0
            let expanded = box.insetBy(dx: -expand, dy: -expand)
            union = union.isNull ? expanded : union.union(expanded)
        }
        return union
    }
    /// Builds a resolution-independent vector template `NSImage` for native AppKit/SwiftUI vibrancy and emphasis.
    public func makeTemplateNSImage(side: CGFloat) -> NSImage {
        let clamped = max(1, side)
        let doc = self
        let image = NSImage(size: NSSize(width: clamped, height: clamped), flipped: true) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext,
                  doc.viewBox.width > 0, doc.viewBox.height > 0,
                  rect.width > 0, rect.height > 0 else {
                return false
            }
            let scale = min(rect.width / doc.viewBox.width, rect.height / doc.viewBox.height)
            let scaledW = doc.viewBox.width * scale
            let scaledH = doc.viewBox.height * scale
            let offsetX = rect.minX + (rect.width - scaledW) * 0.5
            let offsetY = rect.minY + (rect.height - scaledH) * 0.5

            let fitTransform = CGAffineTransform(translationX: -doc.viewBox.minX, y: -doc.viewBox.minY)
                .concatenating(CGAffineTransform(scaleX: scale, y: scale))
                .concatenating(CGAffineTransform(translationX: offsetX, y: offsetY))

            ctx.setFillColor(CGColor(gray: 0, alpha: 1))
            ctx.setStrokeColor(CGColor(gray: 0, alpha: 1))

            for primitive in doc.primitives {
                let cgPath = CGMutablePath()
                for segment in primitive.segments {
                    switch segment {
                    case .move(let pt):
                        cgPath.move(to: pt)
                    case .line(let pt):
                        cgPath.addLine(to: pt)
                    case .quadCurve(let to, let control):
                        cgPath.addQuadCurve(to: to, control: control)
                    case .cubicCurve(let to, let control1, let control2):
                        cgPath.addCurve(to: to, control1: control1, control2: control2)
                    case .close:
                        cgPath.closeSubpath()
                    }
                }
                let combined = primitive.transform.cgTransform.concatenating(fitTransform)
                var xform = combined
                let transformed = cgPath.copy(using: &xform) ?? cgPath

                if primitive.fillEnabled {
                    ctx.addPath(transformed)
                    ctx.fillPath(using: primitive.evenOddFill ? .evenOdd : .winding)
                }
                if primitive.strokeEnabled {
                    ctx.addPath(transformed)
                    ctx.setLineWidth(primitive.effectiveLineWidth(in: rect, viewBox: doc.viewBox))
                    ctx.setLineCap(primitive.lineCap.cgValue)
                    ctx.setLineJoin(primitive.lineJoin.cgValue)
                    ctx.strokePath()
                }
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}

/// Pure-Swift template SVG subset renderer inheriting native AppKit/SwiftUI SF Symbol vibrancy and emphasis.
public struct ChannelSymbolView: View {
    public let document: ChannelSVGDocument

    public init(document: ChannelSVGDocument) {
        self.document = document
    }

    public var body: some View {
        GeometryReader { proxy in
            let side = max(1, min(proxy.size.width, proxy.size.height))
            Image(nsImage: document.makeTemplateNSImage(side: side))
                .renderingMode(.template)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .accessibilityHidden(true)
    }
}

/// Pure-Swift SVG parser for monochrome template channel symbols.
public enum ChannelSVGParser {
    public static let maxSVGBytes = 64 * 1024

    public static func parse(data: Data) -> ChannelSVGDocument? {
        guard !data.isEmpty, data.count <= maxSVGBytes else { return nil }
        guard let rawText = String(data: data, encoding: .utf8) else { return nil }
        let lowered = rawText.lowercased()
        if lowered.contains("<!doctype") || lowered.contains("<!entity") {
            return nil
        }

        let delegate = SVGXMLDelegate()
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.shouldProcessNamespaces = false
        parser.delegate = delegate
        guard parser.parse(), !delegate.failed, !delegate.primitives.isEmpty else {
            return nil
        }
        guard delegate.viewBox.width > 0,
              delegate.viewBox.height > 0,
              delegate.viewBox.minX.isFinite,
              delegate.viewBox.minY.isFinite,
              delegate.viewBox.width.isFinite,
              delegate.viewBox.height.isFinite else {
            return nil
        }
        return ChannelSVGDocument(viewBox: delegate.viewBox, primitives: delegate.primitives)
    }

    public static func parse(url: URL) -> ChannelSVGDocument? {
        guard url.isFileURL else { return nil }
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let fileSize = attrs[.size] as? NSNumber,
              fileSize.intValue > 0,
              fileSize.intValue <= maxSVGBytes else {
            return nil
        }
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        return parse(data: data)
    }

    private struct StyleState {
        var fillEnabled: Bool
        var evenOddFill: Bool
        var strokeEnabled: Bool
        var lineWidth: CGFloat
        var lineCap: ChannelSVGLineCap
        var lineJoin: ChannelSVGLineJoin
        var transform: ChannelSVGAffine
    }

    private final class SVGXMLDelegate: NSObject, XMLParserDelegate {
        var viewBox = CGRect(x: 0, y: 0, width: 24, height: 24)
        var primitives: [ChannelSVGPrimitive] = []
        var failed = false
        private var styleStack: [StyleState] = [
            StyleState(
                fillEnabled: true,
                evenOddFill: false,
                strokeEnabled: false,
                lineWidth: 1.7,
                lineCap: .round,
                lineJoin: .round,
                transform: .identity
            )
        ]

        func parser(
            _ parser: XMLParser,
            didStartElement elementName: String,
            namespaceURI: String?,
            qualifiedName qName: String?,
            attributes attributeDict: [String: String] = [:]
        ) {
            let tag = (elementName.split(separator: ":").last.map(String.init) ?? elementName).lowercased()
            let mergedAttrs = Self.mergeInlineStyle(attributes: attributeDict)
            let parent = styleStack.last ?? StyleState(
                fillEnabled: true,
                evenOddFill: false,
                strokeEnabled: false,
                lineWidth: 1.7,
                lineCap: .round,
                lineJoin: .round,
                transform: .identity
            )
            let current = Self.applying(attributes: mergedAttrs, to: parent)
            styleStack.append(current)

            if tag == "svg" {
                if let vb = mergedAttrs["viewbox"] ?? mergedAttrs["viewBox"],
                   let parsed = Self.parseViewBox(vb) {
                    viewBox = parsed
                } else if let wStr = mergedAttrs["width"], let hStr = mergedAttrs["height"],
                          let w = Self.parseLength(wStr), let h = Self.parseLength(hStr),
                          w > 0, h > 0 {
                    viewBox = CGRect(x: 0, y: 0, width: w, height: h)
                }
                return
            }

            if tag == "g" {
                return
            }

            var segments: [ChannelSVGSegment] = []
            switch tag {
            case "path":
                guard let d = mergedAttrs["d"], !d.isEmpty else { return }
                guard let parsed = SVGPathParser.parse(d) else {
                    failed = true
                    return
                }
                segments = parsed
            case "rect":
                let x = Self.parseLength(mergedAttrs["x"]) ?? 0
                let y = Self.parseLength(mergedAttrs["y"]) ?? 0
                guard let w = Self.parseLength(mergedAttrs["width"]),
                      let h = Self.parseLength(mergedAttrs["height"]),
                      w > 0, h > 0 else { return }
                let rawRX = Self.parseLength(mergedAttrs["rx"])
                let rawRY = Self.parseLength(mergedAttrs["ry"])
                let rx = min(w * 0.5, max(0, rawRX ?? rawRY ?? 0))
                let ry = min(h * 0.5, max(0, rawRY ?? rawRX ?? 0))
                segments = Self.rectSegments(x: x, y: y, width: w, height: h, rx: rx, ry: ry)
            case "circle":
                let cx = Self.parseLength(mergedAttrs["cx"]) ?? 0
                let cy = Self.parseLength(mergedAttrs["cy"]) ?? 0
                guard let r = Self.parseLength(mergedAttrs["r"]), r > 0 else { return }
                segments = Self.ellipseSegments(cx: cx, cy: cy, rx: r, ry: r)
            case "ellipse":
                let cx = Self.parseLength(mergedAttrs["cx"]) ?? 0
                let cy = Self.parseLength(mergedAttrs["cy"]) ?? 0
                guard let rx = Self.parseLength(mergedAttrs["rx"]),
                      let ry = Self.parseLength(mergedAttrs["ry"]),
                      rx > 0, ry > 0 else { return }
                segments = Self.ellipseSegments(cx: cx, cy: cy, rx: rx, ry: ry)
            case "line":
                guard let x1 = Self.parseLength(mergedAttrs["x1"]),
                      let y1 = Self.parseLength(mergedAttrs["y1"]),
                      let x2 = Self.parseLength(mergedAttrs["x2"]),
                      let y2 = Self.parseLength(mergedAttrs["y2"]) else { return }
                segments = [.move(CGPoint(x: x1, y: y1)), .line(CGPoint(x: x2, y: y2))]
            case "polyline":
                guard let ptsStr = mergedAttrs["points"],
                      let pts = Self.parsePoints(ptsStr),
                      pts.count >= 2 else { return }
                segments = [.move(pts[0])] + pts.dropFirst().map { .line($0) }
            case "polygon":
                guard let ptsStr = mergedAttrs["points"],
                      let pts = Self.parsePoints(ptsStr),
                      pts.count >= 2 else { return }
                segments = [.move(pts[0])] + pts.dropFirst().map { .line($0) } + [.close]
            default:
                return
            }

            guard !segments.isEmpty, current.fillEnabled || current.strokeEnabled else { return }
            primitives.append(
                ChannelSVGPrimitive(
                    id: primitives.count,
                    segments: segments,
                    fillEnabled: current.fillEnabled,
                    evenOddFill: current.evenOddFill,
                    strokeEnabled: current.strokeEnabled,
                    lineWidth: current.lineWidth,
                    lineCap: current.lineCap,
                    lineJoin: current.lineJoin,
                    transform: current.transform
                )
            )
        }

        func parser(
            _ parser: XMLParser,
            didEndElement elementName: String,
            namespaceURI: String?,
            qualifiedName qName: String?
        ) {
            if styleStack.count > 1 {
                styleStack.removeLast()
            }
        }

        func parser(_ parser: XMLParser, parseErrorOccurred parseError: Error) {
            failed = true
        }

        private static func mergeInlineStyle(attributes: [String: String]) -> [String: String] {
            var out: [String: String] = [:]
            for (k, v) in attributes {
                out[k.lowercased()] = v
            }
            if let style = out["style"] {
                for decl in style.split(separator: ";") {
                    let parts = decl.split(separator: ":", maxSplits: 1)
                    if parts.count == 2 {
                        let key = parts[0].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                        let val = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
                        out[key] = val
                    }
                }
            }
            return out
        }

        private static func applying(attributes: [String: String], to base: StyleState) -> StyleState {
            var next = base
            if let fill = attributes["fill"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
                next.fillEnabled = (fill != "none" && fill != "transparent")
            }
            if let fillRule = attributes["fill-rule"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
                next.evenOddFill = (fillRule == "evenodd")
            }
            if let stroke = attributes["stroke"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
                next.strokeEnabled = (stroke != "none" && stroke != "transparent")
            }
            if let sw = parseLength(attributes["stroke-width"]), sw >= 0 {
                next.lineWidth = sw
            }
            if let cap = attributes["stroke-linecap"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
               let parsed = ChannelSVGLineCap(rawValue: cap) {
                next.lineCap = parsed
            }
            if let join = attributes["stroke-linejoin"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
               let parsed = ChannelSVGLineJoin(rawValue: join) {
                next.lineJoin = parsed
            }
            if let transformStr = attributes["transform"],
               let local = parseTransform(transformStr) {
                next.transform = base.transform.concatenating(local)
            }
            return next
        }

        private static func parseViewBox(_ raw: String) -> CGRect? {
            let nums = SVGNumberScanner.scanNumbers(raw)
            guard nums.count == 4, nums[2] > 0, nums[3] > 0 else { return nil }
            return CGRect(x: nums[0], y: nums[1], width: nums[2], height: nums[3])
        }

        private static func parseLength(_ raw: String?) -> CGFloat? {
            guard var s = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else {
                return nil
            }
            if s.hasSuffix("px") {
                s.removeLast(2)
            }
            guard let value = Double(s), value.isFinite else { return nil }
            return CGFloat(value)
        }

        private static func parsePoints(_ raw: String) -> [CGPoint]? {
            let nums = SVGNumberScanner.scanNumbers(raw)
            guard nums.count >= 4, nums.count.isMultiple(of: 2) else { return nil }
            var pts: [CGPoint] = []
            pts.reserveCapacity(nums.count / 2)
            for idx in stride(from: 0, to: nums.count, by: 2) {
                pts.append(CGPoint(x: nums[idx], y: nums[idx + 1]))
            }
            return pts
        }

        private static func parseTransform(_ raw: String) -> ChannelSVGAffine? {
            let scalars = Array(raw.utf8)
            var idx = 0
            var result = ChannelSVGAffine.identity
            var found = false

            while idx < scalars.count {
                while idx < scalars.count && (scalars[idx] <= 32 || scalars[idx] == 44) { idx += 1 }
                let nameStart = idx
                while idx < scalars.count && ((scalars[idx] >= 65 && scalars[idx] <= 90) || (scalars[idx] >= 97 && scalars[idx] <= 122)) {
                    idx += 1
                }
                guard idx > nameStart,
                      let name = String(bytes: scalars[nameStart..<idx], encoding: .utf8)?.lowercased() else {
                    break
                }
                while idx < scalars.count && scalars[idx] <= 32 { idx += 1 }
                guard idx < scalars.count, scalars[idx] == 40 else { break }
                idx += 1
                let argsStart = idx
                while idx < scalars.count && scalars[idx] != 41 { idx += 1 }
                guard idx < scalars.count,
                      let argsStr = String(bytes: scalars[argsStart..<idx], encoding: .utf8) else { break }
                idx += 1

                let args = SVGNumberScanner.scanNumbers(argsStr)
                let mat: ChannelSVGAffine
                switch name {
                case "translate":
                    let tx = args.count >= 1 ? args[0] : 0
                    let ty = args.count >= 2 ? args[1] : 0
                    mat = ChannelSVGAffine(a: 1, b: 0, c: 0, d: 1, tx: tx, ty: ty)
                case "scale":
                    guard !args.isEmpty else { continue }
                    let sx = args[0]
                    let sy = args.count >= 2 ? args[1] : sx
                    mat = ChannelSVGAffine(a: sx, b: 0, c: 0, d: sy, tx: 0, ty: 0)
                case "rotate":
                    guard !args.isEmpty else { continue }
                    let rad = args[0] * .pi / 180.0
                    let c = cos(rad)
                    let s = sin(rad)
                    if args.count >= 3 {
                        let cx = args[1]
                        let cy = args[2]
                        let t1 = CGAffineTransform(translationX: cx, y: cy)
                        let r = CGAffineTransform(rotationAngle: rad)
                        let t2 = CGAffineTransform(translationX: -cx, y: -cy)
                        let m = t2.concatenating(r).concatenating(t1)
                        mat = ChannelSVGAffine(a: m.a, b: m.b, c: m.c, d: m.d, tx: m.tx, ty: m.ty)
                    } else {
                        mat = ChannelSVGAffine(a: c, b: s, c: -s, d: c, tx: 0, ty: 0)
                    }
                default:
                    continue
                }
                result = result.concatenating(mat)
                found = true
            }
            return found ? result : nil
        }

        private static func ellipseSegments(cx: CGFloat, cy: CGFloat, rx: CGFloat, ry: CGFloat) -> [ChannelSVGSegment] {
            let k: CGFloat = 0.5522847498307936
            let kx = rx * k
            let ky = ry * k
            return [
                .move(CGPoint(x: cx + rx, y: cy)),
                .cubicCurve(to: CGPoint(x: cx, y: cy + ry), control1: CGPoint(x: cx + rx, y: cy + ky), control2: CGPoint(x: cx + kx, y: cy + ry)),
                .cubicCurve(to: CGPoint(x: cx - rx, y: cy), control1: CGPoint(x: cx - kx, y: cy + ry), control2: CGPoint(x: cx - rx, y: cy + ky)),
                .cubicCurve(to: CGPoint(x: cx, y: cy - ry), control1: CGPoint(x: cx - rx, y: cy - ky), control2: CGPoint(x: cx - kx, y: cy - ry)),
                .cubicCurve(to: CGPoint(x: cx + rx, y: cy), control1: CGPoint(x: cx + kx, y: cy - ry), control2: CGPoint(x: cx + rx, y: cy - ky)),
                .close
            ]
        }

        private static func rectSegments(x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat, rx: CGFloat, ry: CGFloat) -> [ChannelSVGSegment] {
            guard rx > 0, ry > 0 else {
                return [
                    .move(CGPoint(x: x, y: y)),
                    .line(CGPoint(x: x + width, y: y)),
                    .line(CGPoint(x: x + width, y: y + height)),
                    .line(CGPoint(x: x, y: y + height)),
                    .close
                ]
            }
            let k: CGFloat = 0.5522847498307936
            let kx = rx * k
            let ky = ry * k
            let x1 = x + width
            let y1 = y + height
            return [
                .move(CGPoint(x: x + rx, y: y)),
                .line(CGPoint(x: x1 - rx, y: y)),
                .cubicCurve(to: CGPoint(x: x1, y: y + ry), control1: CGPoint(x: x1 - rx + kx, y: y), control2: CGPoint(x: x1, y: y + ry - ky)),
                .line(CGPoint(x: x1, y: y1 - ry)),
                .cubicCurve(to: CGPoint(x: x1 - rx, y: y1), control1: CGPoint(x: x1, y: y1 - ry + ky), control2: CGPoint(x: x1 - rx + kx, y: y1)),
                .line(CGPoint(x: x + rx, y: y1)),
                .cubicCurve(to: CGPoint(x: x, y: y1 - ry), control1: CGPoint(x: x + rx - kx, y: y1), control2: CGPoint(x: x, y: y1 - ry + ky)),
                .line(CGPoint(x: x, y: y + ry)),
                .cubicCurve(to: CGPoint(x: x + rx, y: y), control1: CGPoint(x: x, y: y + ry - ky), control2: CGPoint(x: x + rx - kx, y: y)),
                .close
            ]
        }
    }
}

private enum SVGNumberScanner {
    static func scanNumbers(_ raw: String) -> [CGFloat] {
        var result: [CGFloat] = []
        let bytes = Array(raw.utf8)
        var i = 0
        while i < bytes.count {
            skipSep(bytes, &i)
            guard i < bytes.count else { break }
            if let num = readNumber(bytes, &i) {
                result.append(num)
            } else {
                i += 1
            }
        }
        return result
    }

    static func skipSep(_ bytes: [UInt8], _ i: inout Int) {
        while i < bytes.count {
            let b = bytes[i]
            if b <= 32 || b == 44 { // whitespace or ','
                i += 1
            } else {
                break
            }
        }
    }

    static func readNumber(_ bytes: [UInt8], _ i: inout Int) -> CGFloat? {
        skipSep(bytes, &i)
        let start = i
        guard i < bytes.count else { return nil }
        if bytes[i] == 43 || bytes[i] == 45 { // '+' or '-'
            i += 1
        }
        var hasDigits = false
        while i < bytes.count && bytes[i] >= 48 && bytes[i] <= 57 {
            hasDigits = true
            i += 1
        }
        if i < bytes.count && bytes[i] == 46 { // '.'
            i += 1
            while i < bytes.count && bytes[i] >= 48 && bytes[i] <= 57 {
                hasDigits = true
                i += 1
            }
        }
        guard hasDigits else {
            i = start
            return nil
        }
        if i < bytes.count && (bytes[i] == 101 || bytes[i] == 69) { // 'e' or 'E'
            let expStart = i
            i += 1
            if i < bytes.count && (bytes[i] == 43 || bytes[i] == 45) {
                i += 1
            }
            var hasExpDigits = false
            while i < bytes.count && bytes[i] >= 48 && bytes[i] <= 57 {
                hasExpDigits = true
                i += 1
            }
            if !hasExpDigits {
                i = expStart
            }
        }
        guard let str = String(bytes: bytes[start..<i], encoding: .utf8),
              let val = Double(str), val.isFinite else {
            i = start
            return nil
        }
        return CGFloat(val)
    }

    static func readFlag(_ bytes: [UInt8], _ i: inout Int) -> Bool? {
        skipSep(bytes, &i)
        guard i < bytes.count else { return nil }
        if bytes[i] == 48 { i += 1; return false }
        if bytes[i] == 49 { i += 1; return true }
        return nil
    }
}

private enum SVGPathParser {
    static func parse(_ d: String) -> [ChannelSVGSegment]? {
        let bytes = Array(d.utf8)
        var i = 0
        var cmd: UInt8 = 0
        var current = CGPoint.zero
        var subpathStart = CGPoint.zero
        var lastCubicControl: CGPoint?
        var lastQuadControl: CGPoint?
        var segments: [ChannelSVGSegment] = []

        func isCommand(_ b: UInt8) -> Bool {
            (b >= 65 && b <= 90) || (b >= 97 && b <= 122)
        }

        while i < bytes.count {
            SVGNumberScanner.skipSep(bytes, &i)
            guard i < bytes.count else { break }
            if isCommand(bytes[i]) {
                cmd = bytes[i]
                i += 1
            } else if cmd == 0 {
                return nil
            }

            switch Character(UnicodeScalar(cmd)) {
            case "M", "m":
                guard let x = SVGNumberScanner.readNumber(bytes, &i),
                      let y = SVGNumberScanner.readNumber(bytes, &i) else { return nil }
                let pt = (cmd == 109) ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
                segments.append(.move(pt))
                current = pt
                subpathStart = pt
                lastCubicControl = nil
                lastQuadControl = nil
                cmd = (cmd == 109) ? 108 : 76 // implicit 'l' / 'L'

            case "L", "l":
                guard let x = SVGNumberScanner.readNumber(bytes, &i),
                      let y = SVGNumberScanner.readNumber(bytes, &i) else { return nil }
                let pt = (cmd == 108) ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
                segments.append(.line(pt))
                current = pt
                lastCubicControl = nil
                lastQuadControl = nil

            case "H", "h":
                guard let x = SVGNumberScanner.readNumber(bytes, &i) else { return nil }
                let pt = CGPoint(x: (cmd == 104) ? current.x + x : x, y: current.y)
                segments.append(.line(pt))
                current = pt
                lastCubicControl = nil
                lastQuadControl = nil

            case "V", "v":
                guard let y = SVGNumberScanner.readNumber(bytes, &i) else { return nil }
                let pt = CGPoint(x: current.x, y: (cmd == 118) ? current.y + y : y)
                segments.append(.line(pt))
                current = pt
                lastCubicControl = nil
                lastQuadControl = nil

            case "C", "c":
                guard let x1 = SVGNumberScanner.readNumber(bytes, &i),
                      let y1 = SVGNumberScanner.readNumber(bytes, &i),
                      let x2 = SVGNumberScanner.readNumber(bytes, &i),
                      let y2 = SVGNumberScanner.readNumber(bytes, &i),
                      let x = SVGNumberScanner.readNumber(bytes, &i),
                      let y = SVGNumberScanner.readNumber(bytes, &i) else { return nil }
                let rel = (cmd == 99)
                let c1 = rel ? CGPoint(x: current.x + x1, y: current.y + y1) : CGPoint(x: x1, y: y1)
                let c2 = rel ? CGPoint(x: current.x + x2, y: current.y + y2) : CGPoint(x: x2, y: y2)
                let pt = rel ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
                segments.append(.cubicCurve(to: pt, control1: c1, control2: c2))
                lastCubicControl = c2
                lastQuadControl = nil
                current = pt

            case "S", "s":
                guard let x2 = SVGNumberScanner.readNumber(bytes, &i),
                      let y2 = SVGNumberScanner.readNumber(bytes, &i),
                      let x = SVGNumberScanner.readNumber(bytes, &i),
                      let y = SVGNumberScanner.readNumber(bytes, &i) else { return nil }
                let rel = (cmd == 115)
                let c1: CGPoint
                if let prev = lastCubicControl {
                    c1 = CGPoint(x: 2 * current.x - prev.x, y: 2 * current.y - prev.y)
                } else {
                    c1 = current
                }
                let c2 = rel ? CGPoint(x: current.x + x2, y: current.y + y2) : CGPoint(x: x2, y: y2)
                let pt = rel ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
                segments.append(.cubicCurve(to: pt, control1: c1, control2: c2))
                lastCubicControl = c2
                lastQuadControl = nil
                current = pt

            case "Q", "q":
                guard let x1 = SVGNumberScanner.readNumber(bytes, &i),
                      let y1 = SVGNumberScanner.readNumber(bytes, &i),
                      let x = SVGNumberScanner.readNumber(bytes, &i),
                      let y = SVGNumberScanner.readNumber(bytes, &i) else { return nil }
                let rel = (cmd == 113)
                let c = rel ? CGPoint(x: current.x + x1, y: current.y + y1) : CGPoint(x: x1, y: y1)
                let pt = rel ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
                segments.append(.quadCurve(to: pt, control: c))
                lastQuadControl = c
                lastCubicControl = nil
                current = pt

            case "T", "t":
                guard let x = SVGNumberScanner.readNumber(bytes, &i),
                      let y = SVGNumberScanner.readNumber(bytes, &i) else { return nil }
                let rel = (cmd == 116)
                let c: CGPoint
                if let prev = lastQuadControl {
                    c = CGPoint(x: 2 * current.x - prev.x, y: 2 * current.y - prev.y)
                } else {
                    c = current
                }
                let pt = rel ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
                segments.append(.quadCurve(to: pt, control: c))
                lastQuadControl = c
                lastCubicControl = nil
                current = pt

            case "A", "a":
                guard let rx = SVGNumberScanner.readNumber(bytes, &i),
                      let ry = SVGNumberScanner.readNumber(bytes, &i),
                      let xAxisRot = SVGNumberScanner.readNumber(bytes, &i),
                      let largeArc = SVGNumberScanner.readFlag(bytes, &i),
                      let sweep = SVGNumberScanner.readFlag(bytes, &i),
                      let x = SVGNumberScanner.readNumber(bytes, &i),
                      let y = SVGNumberScanner.readNumber(bytes, &i) else { return nil }
                let pt = (cmd == 97) ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
                segments.append(
                    contentsOf: arcToCubicSegments(
                        from: current,
                        to: pt,
                        rx: rx,
                        ry: ry,
                        xAxisRotationDegrees: xAxisRot,
                        largeArcFlag: largeArc,
                        sweepFlag: sweep
                    )
                )
                current = pt
                lastCubicControl = nil
                lastQuadControl = nil

            case "Z", "z":
                segments.append(.close)
                current = subpathStart
                lastCubicControl = nil
                lastQuadControl = nil
                cmd = 0

            default:
                return nil
            }
        }
        return segments
    }

    /// Exact W3C SVG 1.1 Appendix F.6.5 endpoint-to-center elliptical arc conversion into cubic Bézier curves.
    private static func arcToCubicSegments(
        from p1: CGPoint,
        to p2: CGPoint,
        rx rawRX: CGFloat,
        ry rawRY: CGFloat,
        xAxisRotationDegrees: CGFloat,
        largeArcFlag: Bool,
        sweepFlag: Bool
    ) -> [ChannelSVGSegment] {
        if abs(p1.x - p2.x) < 1e-6 && abs(p1.y - p2.y) < 1e-6 {
            return []
        }
        var rx = abs(rawRX)
        var ry = abs(rawRY)
        if rx < 1e-6 || ry < 1e-6 {
            return [.line(p2)]
        }

        let phi = (xAxisRotationDegrees.truncatingRemainder(dividingBy: 360)) * .pi / 180.0
        let cosPhi = cos(phi)
        let sinPhi = sin(phi)

        let dx = (p1.x - p2.x) * 0.5
        let dy = (p1.y - p2.y) * 0.5
        let x1p = cosPhi * dx + sinPhi * dy
        let y1p = -sinPhi * dx + cosPhi * dy

        var rxSq = rx * rx
        var rySq = ry * ry
        let x1pSq = x1p * x1p
        let y1pSq = y1p * y1p

        // Ensure radii are large enough to reach both endpoints.
        let lambda = x1pSq / rxSq + y1pSq / rySq
        if lambda > 1.0 {
            let scale = sqrt(lambda)
            rx *= scale
            ry *= scale
            rxSq = rx * rx
            rySq = ry * ry
        }

        let sign: CGFloat = (largeArcFlag == sweepFlag) ? -1.0 : 1.0
        let num = max(0, rxSq * rySq - rxSq * y1pSq - rySq * x1pSq)
        let den = rxSq * y1pSq + rySq * x1pSq
        let coef = den > 1e-12 ? sign * sqrt(num / den) : 0

        let cxp = coef * ((rx * y1p) / ry)
        let cyp = coef * (-(ry * x1p) / rx)
        let cx = cosPhi * cxp - sinPhi * cyp + (p1.x + p2.x) * 0.5
        let cy = sinPhi * cxp + cosPhi * cyp + (p1.y + p2.y) * 0.5

        func angle(_ ux: CGFloat, _ uy: CGFloat, _ vx: CGFloat, _ vy: CGFloat) -> CGFloat {
            let dot = ux * vx + uy * vy
            let mag = hypot(ux, uy) * hypot(vx, vy)
            guard mag > 1e-12 else { return 0 }
            let clamped = max(-1.0, min(1.0, dot / mag))
            let a = acos(clamped)
            return (ux * vy - uy * vx) < 0 ? -a : a
        }

        let theta1 = angle(1, 0, (x1p - cxp) / rx, (y1p - cyp) / ry)
        var deltaTheta = angle(
            (x1p - cxp) / rx,
            (y1p - cyp) / ry,
            (-x1p - cxp) / rx,
            (-y1p - cyp) / ry
        )
        if !sweepFlag && deltaTheta > 0 {
            deltaTheta -= 2.0 * .pi
        } else if sweepFlag && deltaTheta < 0 {
            deltaTheta += 2.0 * .pi
        }

        let segmentCount = max(1, Int(ceil(abs(deltaTheta) / (.pi * 0.5))))
        let step = deltaTheta / CGFloat(segmentCount)
        let alpha = (4.0 / 3.0) * tan(step * 0.25)

        var out: [ChannelSVGSegment] = []
        out.reserveCapacity(segmentCount)
        var t1 = theta1

        for _ in 0..<segmentCount {
            let t2 = t1 + step
            let sinT1 = sin(t1)
            let cosT1 = cos(t1)
            let sinT2 = sin(t2)
            let cosT2 = cos(t2)

            let ex1 = rx * cosT1
            let ey1 = ry * sinT1
            let ex2 = rx * cosT2
            let ey2 = ry * sinT2

            let cp1x = ex1 - alpha * rx * sinT1
            let cp1y = ey1 + alpha * ry * cosT1
            let cp2x = ex2 + alpha * rx * sinT2
            let cp2y = ey2 - alpha * ry * cosT2

            func map(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                CGPoint(
                    x: cosPhi * x - sinPhi * y + cx,
                    y: sinPhi * x + cosPhi * y + cy
                )
            }

            out.append(.cubicCurve(to: map(ex2, ey2), control1: map(cp1x, cp1y), control2: map(cp2x, cp2y)))
            t1 = t2
        }
        return out
    }
}

/// Thread-safe cache and resolver for the 30 bundled canonical channel SVGs plus external plugin `icon.svg`.
/// Guarantees zero synchronous disk reads inside SwiftUI `body` for external plugins.
@MainActor
@Observable
public final class ChannelSymbolLoader {
    public static let shared = ChannelSymbolLoader()

    public nonisolated static let canonicalSlugs: [String] = [
        "netflix", "primevideo", "appletv", "apple-music", "apple-podcasts",
        "audible", "bilibili", "crunchyroll", "disneyplus", "douban", "douyin",
        "hulu", "imdb", "iqiyi", "kindle", "max", "mgtv",
        "migu", "mini4k", "netease-music", "paramountplus", "qq-music",
        "soundcloud", "spotify", "tencent-video", "twitch", "weread",
        "xigua", "ximalaya", "youku", "youtube", "youtube-music"
    ]

    private nonisolated static let cacheLock = NSLock()
    private nonisolated(unsafe) static var bundledCache: [String: ChannelSVGDocument] = [:]
    private nonisolated(unsafe) static var bundledMissing: Set<String> = []
    private nonisolated(unsafe) static var externalCache: [String: ExternalCacheEntry] = [:]
    private nonisolated static let maxExternalEntries = 128

    private struct ExternalCacheEntry {
        let document: ChannelSVGDocument?
        let mtime: Date?
        let size: Int?
    }

    public private(set) var revision: Int = 0

    @ObservationIgnored
    private var inFlightExternalDirs: Set<String> = []
    @ObservationIgnored
    private var templateImageCache: [String: NSImage] = [:]

    public init() {}

    /// Maps a built-in/bundled plugin ID or home URL to its canonical SVG slug.
    public nonisolated static func slug(forChannelID channelID: String?, homeURL: String? = nil) -> String? {
        if let rawID = channelID?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !rawID.isEmpty {
            let suffix = rawID.split(separator: ".").last.map(String.init) ?? rawID
            if let mapped = slugFromToken(suffix) {
                return mapped
            }
            if let mapped = slugFromToken(rawID) {
                return mapped
            }
        }
        if let rawURL = homeURL, let host = URL(string: rawURL)?.host?.lowercased(), !host.isEmpty {
            if host.contains("netflix.") { return "netflix" }
            if host.contains("primevideo.") || host.contains("amazonvideo.") { return "primevideo" }
            // Check Audible and Kindle Cloud Reader (read.amazon.*) BEFORE Prime Video's generic amazon. fallback.
            if host.contains("audible.") { return "audible" }
            if host.hasPrefix("read.amazon.") || host.contains(".read.amazon.") { return "kindle" }
            if host.contains("amazon.") && rawURL.lowercased().contains("/video") { return "primevideo" }
            // Check Apple Music & Podcasts BEFORE Apple TV, and WeRead / y.qq.com BEFORE .qq.com.
            if host == "music.apple.com" || host.hasSuffix(".music.apple.com") { return "apple-music" }
            if host == "podcasts.apple.com" || host.hasSuffix(".podcasts.apple.com") { return "apple-podcasts" }
            if host == "tv.apple.com" || host.hasSuffix(".tv.apple.com") { return "appletv" }
            if host == "music.163.com" || host.hasSuffix(".music.163.com") { return "netease-music" }
            if host == "weread.qq.com" || host.hasSuffix(".weread.qq.com") || host.contains("weread.") { return "weread" }
            if host == "y.qq.com" || host.hasSuffix(".y.qq.com") { return "qq-music" }
            if host.contains("soundcloud.") { return "soundcloud" }
            if host.contains("ximalaya.") { return "ximalaya" }
            if host.contains("bilibili.") { return "bilibili" }
            if host.contains("crunchyroll.") { return "crunchyroll" }
            if host.contains("disneyplus.") { return "disneyplus" }
            if host.contains("douban.") { return "douban" }
            if host.contains("douyin.") { return "douyin" }
            if host.contains("hulu.") { return "hulu" }
            if host.contains("imdb.") { return "imdb" }
            if host.contains("iqiyi.") { return "iqiyi" }
            if host.contains("max.com") || host.contains("hbomax.") { return "max" }
            if host.contains("mgtv.") { return "mgtv" }
            if host.contains("miguvideo.") || host.contains("migu.") { return "migu" }
            if host.contains("mini4k.") { return "mini4k" }
            if host.contains("paramountplus.") { return "paramountplus" }
            if host.contains("spotify.") { return "spotify" }
            if host == "v.qq.com" || host.hasSuffix(".qq.com") { return "tencent-video" }
            if host.contains("twitch.") { return "twitch" }
            if host.contains("ixigua.") || host.contains("xigua.") { return "xigua" }
            if host.contains("youku.") { return "youku" }
            // Check music.youtube.com BEFORE youtube. so YouTube Music resolves distinctly.
            if host == "music.youtube.com" || host.hasSuffix(".music.youtube.com") { return "youtube-music" }
            if host.contains("youtube.") || host == "youtu.be" { return "youtube" }
        }
        return nil
    }

    private nonisolated static func slugFromToken(_ token: String) -> String? {
        switch token {
        case "netflix": return "netflix"
        case "primevideo", "prime-video": return "primevideo"
        case "appletv", "apple-tv": return "appletv"
        case "applemusic", "apple-music": return "apple-music"
        case "applepodcasts", "apple-podcasts": return "apple-podcasts"
        case "audible": return "audible"
        case "bilibili": return "bilibili"
        case "crunchyroll": return "crunchyroll"
        case "disneyplus", "disney-plus": return "disneyplus"
        case "douban": return "douban"
        case "douyin": return "douyin"
        case "hulu": return "hulu"
        case "imdb": return "imdb"
        case "iqiyi": return "iqiyi"
        case "kindle": return "kindle"
        case "max", "hbomax": return "max"
        case "mgtv": return "mgtv"
        case "migu", "miguvideo": return "migu"
        case "mini4k": return "mini4k"
        case "neteasemusic", "netease-music": return "netease-music"
        case "paramountplus", "paramount-plus": return "paramountplus"
        case "qqmusic", "qq-music": return "qq-music"
        case "soundcloud": return "soundcloud"
        case "spotify": return "spotify"
        case "tencentvideo", "tencent-video": return "tencent-video"
        case "twitch": return "twitch"
        case "weread": return "weread"
        case "xigua", "ixigua": return "xigua"
        case "ximalaya": return "ximalaya"
        case "youku": return "youku"
        case "youtube": return "youtube"
        case "youtubemusic", "youtube-music": return "youtube-music"
        default: return nil
        }
    }

    /// Resolves the `Scena_ScenaDesignSystem.bundle` safely for both packaged `.app` bundles and SwiftPM tests.
    public nonisolated static func resourceBundle() -> Bundle? {
        let bundleName = "Scena_ScenaDesignSystem.bundle"
        var candidates: [URL] = []
        if let resURL = Bundle.main.resourceURL {
            candidates.append(resURL.appendingPathComponent(bundleName, isDirectory: true))
        }
        candidates.append(Bundle.main.bundleURL.appendingPathComponent(bundleName, isDirectory: true))
        candidates.append(Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent(bundleName, isDirectory: true))
        for url in candidates {
            if let bundle = Bundle(url: url) {
                return bundle
            }
        }
        for loaded in Bundle.allBundles where loaded.bundleURL.lastPathComponent == bundleName {
            return loaded
        }
        return Bundle.module
    }

    public nonisolated static func bundledSymbolURL(slug: String) -> URL? {
        guard let bundle = resourceBundle() else { return nil }
        let subdirectories: [String?] = ["Resources/ChannelSymbols", "ChannelSymbols", nil]
        for subdir in subdirectories {
            if let url = bundle.url(forResource: slug, withExtension: "svg", subdirectory: subdir) {
                return url
            }
        }
        if let resURL = bundle.resourceURL {
            let direct = [
                resURL.appendingPathComponent("Resources/ChannelSymbols/\(slug).svg"),
                resURL.appendingPathComponent("ChannelSymbols/\(slug).svg"),
                resURL.appendingPathComponent("\(slug).svg")
            ]
            for url in direct where FileManager.default.fileExists(atPath: url.path) {
                return url
            }
        }
        return nil
    }

    public nonisolated static func bundledSymbol(slug: String) -> ChannelSVGDocument? {
        let key = slug.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !key.isEmpty else { return nil }
        let cached: (found: Bool, doc: ChannelSVGDocument?) = cacheLock.withLock {
            if let hit = bundledCache[key] { return (true, hit) }
            if bundledMissing.contains(key) { return (true, nil) }
            return (false, nil)
        }
        if cached.found { return cached.doc }

        let parsed = bundledSymbolURL(slug: key).flatMap { ChannelSVGParser.parse(url: $0) }
        cacheLock.withLock {
            if let parsed {
                bundledCache[key] = parsed
            } else {
                bundledMissing.insert(key)
            }
        }
        return parsed
    }

    public nonisolated static func bundledSymbol(channelID: String?, homeURL: String? = nil) -> ChannelSVGDocument? {
        guard let slug = slug(forChannelID: channelID, homeURL: homeURL) else { return nil }
        return bundledSymbol(slug: slug)
    }

    /// Validates that `pluginDirectoryURL/icon.svg` stays strictly inside `pluginDirectoryURL` and obeys size cap.
    public nonisolated static func loadExternalSymbol(in pluginDirectoryURL: URL) -> ChannelSVGDocument? {
        let baseDir = pluginDirectoryURL.resolvingSymlinksInPath().standardizedFileURL
        let basePrefix = baseDir.path.hasSuffix("/") ? baseDir.path : baseDir.path + "/"
        let candidate = baseDir.appendingPathComponent("icon.svg")
        guard FileManager.default.fileExists(atPath: candidate.path) else { return nil }
        let resolved = candidate.resolvingSymlinksInPath().standardizedFileURL
        guard resolved.path.hasPrefix(basePrefix) else { return nil }
        return ChannelSVGParser.parse(url: resolved)
    }

    /// Returns a cached resolution-independent template `NSImage` for a bundled slug or channel ID.
    public func templateImage(named key: String, side: CGFloat = 16) -> NSImage? {
        let normalized = key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty else { return nil }
        let clampedSide = max(1, side)
        let resolvedSlug = Self.bundledSymbolURL(slug: normalized) != nil
            ? normalized
            : (Self.slug(forChannelID: normalized) ?? normalized)
        let cacheKey = "\(resolvedSlug)@\(Int((clampedSide * 2).rounded()))"
        if let cached = templateImageCache[cacheKey] {
            return cached
        }
        guard let doc = Self.bundledSymbol(slug: resolvedSlug) else { return nil }
        let image = doc.makeTemplateNSImage(side: clampedSide)
        templateImageCache[cacheKey] = image
        return image
    }

    /// Synchronous cache-only lookup safe inside SwiftUI `body`.
    /// Prefers bundled canonical SF-style SVG; falls back to cached external `icon.svg`.
    public func symbol(forChannelID channelID: String?, homeURL: String? = nil, pluginDirectoryURL: URL? = nil) -> ChannelSVGDocument? {
        _ = revision
        if let bundled = Self.bundledSymbol(channelID: channelID, homeURL: homeURL) {
            return bundled
        }
        guard let dir = pluginDirectoryURL else { return nil }
        let key = dir.standardizedFileURL.path
        return Self.cacheLock.withLock { Self.externalCache[key]?.document }
    }

    /// Triggers off-main load/refresh of an external plugin's `icon.svg` if not yet cached.
    public func ensureExternalSymbolLoaded(for pluginDirectoryURL: URL?) {
        guard let pluginDirectoryURL else { return }
        let key = pluginDirectoryURL.standardizedFileURL.path
        let alreadyCached = Self.cacheLock.withLock { Self.externalCache[key] != nil }
        if alreadyCached || inFlightExternalDirs.contains(key) {
            return
        }
        inFlightExternalDirs.insert(key)
        let dirURL = pluginDirectoryURL
        Task { @MainActor [weak self] in
            let entry = await Task.detached(priority: .utility) { () -> ExternalCacheEntry in
                let iconURL = dirURL.appendingPathComponent("icon.svg")
                let attrs = try? FileManager.default.attributesOfItem(atPath: iconURL.path)
                let mtime = attrs?[.modificationDate] as? Date
                let size = (attrs?[.size] as? NSNumber)?.intValue
                let doc = Self.loadExternalSymbol(in: dirURL)
                return ExternalCacheEntry(document: doc, mtime: mtime, size: size)
            }.value

            Self.cacheLock.withLock {
                if Self.externalCache.count >= Self.maxExternalEntries {
                    Self.externalCache.removeAll(keepingCapacity: true)
                }
                Self.externalCache[key] = entry
            }

            guard let self else { return }
            self.inFlightExternalDirs.remove(key)
            if entry.document != nil {
                self.revision += 1
            }
        }
    }

    public func invalidateExternalSymbols() {
        Self.cacheLock.withLock {
            Self.externalCache.removeAll()
        }
        inFlightExternalDirs.removeAll()
        revision += 1
    }
}
