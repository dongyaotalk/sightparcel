import AppKit
import CoreText

// macOS-native single-line text shaping and rasterization into a straight RGBA8
// coverage mask. The stored mask is the cross-platform pixel source; no font
// files or third-party text engines are bundled.
enum TextMask {
    struct Result {
        let data: Data
        let width: Int
        let height: Int
    }

    static let minFontSize: CGFloat = 8
    static let maxFontSize: CGFloat = 512
    static let defaultFontSize: CGFloat = 20

    static func fontName(size: CGFloat) -> String {
        NSFont.systemFont(ofSize: size).fontName
    }

    static func make(text: String, fontSize: CGFloat) throws -> Result {
        guard !text.isEmpty, text.count <= 256, text.utf8.count <= 1024,
              !text.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            throw CaptureFailure(Int32(SP_INVALID))
        }
        guard fontSize.isFinite, fontSize >= minFontSize, fontSize <= maxFontSize else {
            throw CaptureFailure(Int32(SP_INVALID))
        }
        let font = NSFont.systemFont(ofSize: fontSize)
        let attributes: [NSAttributedString.Key: Any] = [.font: font]
        let attributed = NSAttributedString(string: text, attributes: attributes)
        let line = CTLineCreateWithAttributedString(attributed)

        // Explicit glyph audit after CoreText's automatic system fallback: any
        // non-whitespace scalar without a glyph rejects the commit (no tofu or
        // silently dropped characters).
        var missing = false
        let runs = CTLineGetGlyphRuns(line) as? [CTRun] ?? []
        let ns = text as NSString
        for run in runs {
            let count = CTRunGetGlyphCount(run)
            if count == 0 { continue }
            // CoreText's last-resort fallback still returns non-zero glyph IDs;
            // treat any LastResort run as a missing glyph instead of drawing tofu.
            let attrs = CTRunGetAttributes(run) as NSDictionary
            if let runFont = attrs[kCTFontAttributeName as String] {
                let font = runFont as! CTFont
                let name = CTFontCopyPostScriptName(font) as String
                if name.localizedCaseInsensitiveContains("LastResort") {
                    missing = true
                }
            }
            var glyphs = [CGGlyph](repeating: 0, count: count)
            var indices = [CFIndex](repeating: 0, count: count)
            CTRunGetGlyphs(run, CFRange(location: 0, length: count), &glyphs)
            CTRunGetStringIndices(run, CFRange(location: 0, length: count), &indices)
            for i in 0..<count where glyphs[i] == 0 {
                let idx = indices[i]
                if idx >= 0, idx < ns.length {
                    let scalar = ns.substring(with: NSRange(location: idx, length: 1))
                    if !scalar.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        missing = true
                    }
                } else {
                    missing = true
                }
            }
        }
        if missing { throw TextMaskFailure.missingGlyph }

        var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
        let typographicWidth = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
        let bounds = CTLineGetBoundsWithOptions(line, [.useGlyphPathBounds])
        let pad: CGFloat = 2
        let width = Int(ceil(max(typographicWidth, bounds.width) + pad * 2))
        let height = Int(ceil(max(ascent + descent, bounds.height) + pad * 2))
        guard width > 0, height > 0, width <= 4096, height <= 4096,
              width * height <= 4 * 1024 * 1024 else {
            throw TextMaskFailure.tooLarge
        }
        var data = Data(count: width * height * 4)
        let ok: Bool = data.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress,
                  let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let ctx = CGContext(
                    data: base, width: width, height: height,
                    bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else { return false }
            ctx.setAllowsAntialiasing(true)
            ctx.setShouldAntialias(true)
            ctx.setShouldSmoothFonts(false)
            ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
            ctx.textPosition = CGPoint(x: pad, y: pad + descent)
            CTLineDraw(line, ctx)
            return true
        }
        guard ok else { throw TextMaskFailure.tooLarge }
        // Convert premultiplied white coverage to straight alpha mask: RGB=255
        // where covered (zero RGB at alpha 0), so Rust can tint with any color.
        data.withUnsafeMutableBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            for i in stride(from: 0, to: bytes.count, by: 4) {
                if bytes[i + 3] == 0 {
                    bytes[i] = 0; bytes[i + 1] = 0; bytes[i + 2] = 0
                } else {
                    bytes[i] = 255; bytes[i + 1] = 255; bytes[i + 2] = 255
                }
            }
        }
        return Result(data: data, width: width, height: height)
    }
}

enum TextMaskFailure: LocalizedError {
    case missingGlyph
    case tooLarge

    var errorDescription: String? {
        switch self {
        case .missingGlyph: return L10n.textMissingGlyph
        case .tooLarge: return L10n.textTooLarge
        }
    }
}
