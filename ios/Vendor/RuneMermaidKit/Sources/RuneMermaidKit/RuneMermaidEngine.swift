import CoreGraphics
import CoreText
import Foundation
import RuneMermaid
import Synchronization
#if canImport(UIKit)
import UIKit
#endif

// MARK: - Public Scene Model

/// An sRGB-encoded RGBA color with components in `0...1`.
public struct RuneMermaidColor: Sendable, Hashable, Equatable {
    public let r: Double
    public let g: Double
    public let b: Double
    public let a: Double

    public init(r: Double, g: Double, b: Double, a: Double) {
        self.r = r
        self.g = g
        self.b = b
        self.a = a
    }

    public var cgColor: CGColor {
        CGColor(
            colorSpace: Self.sRGBColorSpace,
            components: [CGFloat(r), CGFloat(g), CGFloat(b), CGFloat(a)]
        ) ?? CGColor(red: CGFloat(r), green: CGFloat(g), blue: CGFloat(b), alpha: CGFloat(a))
    }

    private static let sRGBColorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
}

public enum RuneMermaidAlign: String, Sendable, Hashable, Equatable {
    case left = "l"
    case center = "c"
    case right = "r"
}

public enum RuneMermaidLineCap: String, Sendable, Hashable, Equatable {
    case butt = "b"
    case round = "r"
    case square = "s"

    public var cgLineCap: CGLineCap {
        switch self {
        case .butt: .butt
        case .round: .round
        case .square: .square
        }
    }
}

public enum RuneMermaidPieceKind: String, Sendable, Hashable, Equatable {
    case node
    case edge
    case frame
    case chrome
}

public enum RuneMermaidDrawOp: Sendable, Equatable {
    case fill(points: [CGPoint], color: RuneMermaidColor)
    case stroke(points: [CGPoint], closed: Bool, width: CGFloat, cap: RuneMermaidLineCap, color: RuneMermaidColor)
}

/// UTF-16 code-unit range inside a label's `text`, directly usable with `NSRange` / `NSAttributedString`.
public struct RuneMermaidCodeRange: Sendable, Hashable, Equatable {
    public let location: Int
    public let length: Int

    public init(location: Int, length: Int) {
        self.location = location
        self.length = length
    }

    public var nsRange: NSRange {
        NSRange(location: location, length: length)
    }
}

public struct RuneMermaidLabel: Sendable, Equatable {
    public let text: String
    public let origin: CGPoint
    public let size: CGSize
    public let align: RuneMermaidAlign
    public let fontSize: CGFloat
    public let fontWeight: CGFloat
    public let lineHeight: CGFloat
    public let isMono: Bool
    public let isItalic: Bool
    public let color: RuneMermaidColor
    public let background: RuneMermaidColor?
    public let wraps: Bool
    public let codeRanges: [RuneMermaidCodeRange]

    public var frame: CGRect {
        CGRect(origin: origin, size: size)
    }
}

public struct RuneMermaidPiece: Sendable, Equatable {
    public let key: String
    public let kind: RuneMermaidPieceKind
    public let bounds: CGRect
    public let ops: [RuneMermaidDrawOp]
    public let labels: [RuneMermaidLabel]
}

public struct RuneMermaidScene: Sendable, Equatable {
    /// Full unscaled diagram width in points (matching all op, label, and piece coordinates).
    public let width: CGFloat
    /// Full unscaled diagram height in points (matching all op, label, and piece coordinates).
    public let height: CGFloat
    /// Fit scale (`<= 1.0`) computed against `maxWidth`.
    public let scale: CGFloat
    /// Fitted content width (`width * scale`, held monotonically during streaming).
    public let fittedWidth: CGFloat
    /// Fitted content height (`height * scale`, held monotonically during streaming).
    public let fittedHeight: CGFloat
    public let cardPad: CGFloat
    public let turned: Bool
    public let surface: RuneMermaidColor
    public let surfaceBorder: RuneMermaidColor
    /// Subtle pill fill for inline code spans (`label.codeRanges`) inside prose labels.
    public let codePill: RuneMermaidColor
    public let title: String?
    public let diagramType: String?
    public let pieces: [RuneMermaidPiece]

    public var size: CGSize { CGSize(width: width, height: height) }
    public var fittedSize: CGSize { CGSize(width: fittedWidth, height: fittedHeight) }
}

public enum RuneMermaidStreamMode: UInt8, Sendable, Hashable, Equatable {
    /// Fresh layout with no steady streaming memory.
    case still = 0
    /// Streaming layout held monotonically to previous builds for the same `streamID`.
    case growing = 1
    /// Final settled layout: evicts steady memory for `streamID` and lays out fresh.
    case settled = 2
}

// MARK: - Engine Entry Points

public enum RuneMermaidEngine {
    /// Parses, lays out, and returns a native vector scene for Mermaid `source`.
    ///
    /// Thread-safe: may be called from any thread or Swift concurrency executor.
    public static func render(
        source: String,
        dark: Bool,
        maxWidth: CGFloat = 680,
        mode: RuneMermaidStreamMode = .still,
        streamID: UInt64 = 0
    ) -> RuneMermaidScene? {
        guard !source.isEmpty else { return nil }
        var outLen: Int = 0
        let rawPtr: UnsafeMutablePointer<UInt8>? = source.utf8.withContiguousStorageIfAvailable { buf in
            rune_mermaid_render_json(
                buf.baseAddress,
                buf.count,
                dark,
                Float(maxWidth),
                mode.rawValue,
                streamID,
                coreTextMeasureCallback,
                nil,
                &outLen
            )
        } ?? Array(source.utf8).withUnsafeBufferPointer { buf in
            rune_mermaid_render_json(
                buf.baseAddress,
                buf.count,
                dark,
                Float(maxWidth),
                mode.rawValue,
                streamID,
                coreTextMeasureCallback,
                nil,
                &outLen
            )
        }

        guard let rawPtr, outLen > 0 else { return nil }
        defer { rune_mermaid_free_string(rawPtr, outLen) }

        let data = Data(bytesNoCopy: rawPtr, count: outLen, deallocator: .none)
        guard let wire = try? JSONDecoder().decode(WireScene.self, from: data) else {
            return nil
        }
        return wire.toPublic()
    }

    /// Returns `true` if `source` parses as a supported Mermaid diagram.
    public static func isSupported(_ source: String) -> Bool {
        guard !source.isEmpty else { return false }
        return source.utf8.withContiguousStorageIfAvailable { buf in
            rune_mermaid_is_supported(buf.baseAddress, buf.count)
        } ?? Array(source.utf8).withUnsafeBufferPointer { buf in
            rune_mermaid_is_supported(buf.baseAddress, buf.count)
        }
    }

    /// Evicts any steady-layout streaming memory held for `streamID`.
    public static func dropStream(_ streamID: UInt64) {
        rune_mermaid_drop_stream(streamID)
    }
}

// MARK: - CoreText Text Measurement Callback

private let coreTextMeasureCallback: RuneMermaidMeasureFn = { _, utf8Ptr, utf8Len, fontSize, fontWeight, isMono, maxWidth, outWidth, outHeight in
    guard let utf8Ptr, utf8Len > 0 else {
        outWidth?.pointee = 0
        outHeight?.pointee = max(fontSize * 1.25, 1)
        return
    }
    let bytes = UnsafeBufferPointer(start: utf8Ptr, count: utf8Len)
    let text = String(decoding: bytes, as: UTF8.self)
    let size = CoreTextMeasurer.measure(
        text: text,
        fontSize: CGFloat(fontSize),
        fontWeight: CGFloat(fontWeight),
        isMono: isMono,
        maxWidth: maxWidth > 0 ? CGFloat(maxWidth) : nil
    )
    outWidth?.pointee = Float(size.width)
    outHeight?.pointee = Float(size.height)
}

private enum CoreTextMeasurer {
    private struct FontKey: Hashable, Sendable {
        let sizeTenths: Int
        let weightBucket: Int
        let isMono: Bool
    }

    private struct SendableFont: @unchecked Sendable {
        let font: CTFont
    }

    private static let fontCache = Mutex<[FontKey: SendableFont]>([:])

    static func measure(
        text: String,
        fontSize: CGFloat,
        fontWeight: CGFloat,
        isMono: Bool,
        maxWidth: CGFloat?
    ) -> CGSize {
        let font = cachedFont(size: fontSize, weight: fontWeight, isMono: isMono)
        let attrs: [CFString: Any] = [kCTFontAttributeName: font]
        guard let attrStr = CFAttributedStringCreate(nil, text as CFString, attrs as CFDictionary) else {
            return CGSize(width: 0, height: ceil(fontSize * 1.25))
        }
        let framesetter = CTFramesetterCreateWithAttributedString(attrStr)
        let limitW = maxWidth.map { max($0, 1) } ?? .greatestFiniteMagnitude
        let constraints = CGSize(width: limitW, height: .greatestFiniteMagnitude)
        let fit = CTFramesetterSuggestFrameSizeWithConstraints(
            framesetter,
            CFRange(location: 0, length: 0),
            nil,
            constraints,
            nil
        )
        return CGSize(width: ceil(fit.width), height: ceil(fit.height))
    }

    private static func cachedFont(size: CGFloat, weight: CGFloat, isMono: Bool) -> CTFont {
        let bucket = weightBucket(weight)
        let key = FontKey(
            sizeTenths: Int((size * 10).rounded()),
            weightBucket: bucket,
            isMono: isMono
        )
        if let hit = fontCache.withLock({ $0[key] }) {
            return hit.font
        }
        let created = makeFont(size: size, weightBucket: bucket, isMono: isMono)
        fontCache.withLock { cache in
            if cache.count >= 64 {
                cache.removeAll(keepingCapacity: true)
            }
            cache[key] = SendableFont(font: created)
        }
        return created
    }

    private static func weightBucket(_ cssWeight: CGFloat) -> Int {
        switch cssWeight {
        case ..<250: 200
        case ..<350: 300
        case ..<450: 400
        case ..<550: 500
        case ..<650: 600
        case ..<750: 700
        case ..<850: 800
        default: 900
        }
    }

    private static func makeFont(size: CGFloat, weightBucket: Int, isMono: Bool) -> CTFont {
        #if canImport(UIKit)
        let uiWeight: UIFont.Weight = switch weightBucket {
        case 200: .thin
        case 300: .light
        case 400: .regular
        case 500: .medium
        case 600: .semibold
        case 700: .bold
        case 800: .heavy
        default: .black
        }
        let uiFont = isMono
            ? UIFont.monospacedSystemFont(ofSize: size, weight: uiWeight)
            : UIFont.systemFont(ofSize: size, weight: uiWeight)
        return uiFont as CTFont
        #else
        if isMono {
            return CTFontCreateWithName("Menlo" as CFString, size, nil)
        }
        return CTFontCreateUIFontForLanguage(.system, size, nil) ?? CTFontCreateWithName("Helvetica" as CFString, size, nil)
        #endif
    }
}

// MARK: - Wire JSON Decoding

private struct WireScene: Decodable {
    let width: Double
    let height: Double
    let scale: Double
    let fittedWidth: Double
    let fittedHeight: Double
    let cardPad: Double
    let turned: Bool
    let surface: [Double]
    let surfaceBorder: [Double]
    let codePill: [Double]
    let title: String?
    let diagramType: String?
    let pieces: [WirePiece]

    func toPublic() -> RuneMermaidScene {
        RuneMermaidScene(
            width: CGFloat(width),
            height: CGFloat(height),
            scale: CGFloat(scale),
            fittedWidth: CGFloat(fittedWidth),
            fittedHeight: CGFloat(fittedHeight),
            cardPad: CGFloat(cardPad),
            turned: turned,
            surface: decodeColor(surface),
            surfaceBorder: decodeColor(surfaceBorder),
            codePill: decodeColor(codePill),
            title: title,
            diagramType: diagramType,
            pieces: pieces.map { $0.toPublic() }
        )
    }
}

private struct WirePiece: Decodable {
    let key: String
    let kind: String
    let bounds: [Double]
    let ops: [WireOp]
    let labels: [WireLabel]

    func toPublic() -> RuneMermaidPiece {
        let rect: CGRect = if bounds.count >= 4 {
            CGRect(x: bounds[0], y: bounds[1], width: bounds[2], height: bounds[3])
        } else {
            .zero
        }
        return RuneMermaidPiece(
            key: key,
            kind: RuneMermaidPieceKind(rawValue: kind) ?? .chrome,
            bounds: rect,
            ops: ops.compactMap { $0.toPublic() },
            labels: labels.map { $0.toPublic() }
        )
    }
}

private struct WireOp: Decodable {
    let t: String
    let p: [Double]
    let c: [Double]
    let cl: Bool?
    let w: Double?
    let cap: String?

    func toPublic() -> RuneMermaidDrawOp? {
        var pts: [CGPoint] = []
        pts.reserveCapacity(p.count / 2)
        var i = 0
        while i + 1 < p.count {
            pts.append(CGPoint(x: p[i], y: p[i + 1]))
            i += 2
        }
        let color = decodeColor(c)
        switch t {
        case "f":
            return .fill(points: pts, color: color)
        case "s":
            return .stroke(
                points: pts,
                closed: cl ?? false,
                width: CGFloat(w ?? 1.0),
                cap: cap.flatMap(RuneMermaidLineCap.init(rawValue:)) ?? .round,
                color: color
            )
        default:
            return nil
        }
    }
}

private struct WireLabel: Decodable {
    let tx: String
    let at: [Double]
    let sz: [Double]
    let al: String
    let fs: Double
    let fw: Double
    let lh: Double?
    let m: Bool
    let it: Bool?
    let c: [Double]
    let bg: [Double]?
    let wr: Bool
    let cd: [[Int]]

    func toPublic() -> RuneMermaidLabel {
        let origin = at.count >= 2 ? CGPoint(x: at[0], y: at[1]) : .zero
        let size = sz.count >= 2 ? CGSize(width: sz[0], height: sz[1]) : .zero
        let ranges: [RuneMermaidCodeRange] = cd.compactMap { pair in
            guard pair.count >= 2, pair[1] > 0 else { return nil }
            return RuneMermaidCodeRange(location: pair[0], length: pair[1])
        }
        return RuneMermaidLabel(
            text: tx,
            origin: origin,
            size: size,
            align: RuneMermaidAlign(rawValue: al) ?? .left,
            fontSize: CGFloat(fs),
            fontWeight: CGFloat(fw),
            lineHeight: CGFloat(lh ?? (fs * 1.25)),
            isMono: m,
            isItalic: it ?? false,
            color: decodeColor(c),
            background: bg.map(decodeColor),
            wraps: wr,
            codeRanges: ranges
        )
    }
}

private func decodeColor(_ arr: [Double]) -> RuneMermaidColor {
    guard arr.count >= 4 else {
        return RuneMermaidColor(r: 0, g: 0, b: 0, a: 0)
    }
    return RuneMermaidColor(r: arr[0], g: arr[1], b: arr[2], a: arr[3])
}