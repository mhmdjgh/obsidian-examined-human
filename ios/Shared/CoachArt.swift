import SwiftUI
import UIKit

/// The page's coach and lamp drawings (android/web/coach-art.ts) for widgets and notifications. They come from
/// coach-art.json: absolute M/L/C/Z paths stacked in the page's layer order, written by ios/web-build.mjs and
/// checked against the page by ios/tools/check-art.mjs.
enum CoachArt {
    struct Layer {
        let path: Path
        /// "#RRGGBB"
        let fillHex: String?
        let strokeHex: String?
        let width: CGFloat
        let alpha: Double
        var fill: Color? { fillHex.flatMap(CoachArt.color) }
        var stroke: Color? { strokeHex.flatMap(CoachArt.color) }
    }

    static let coachBox = CGSize(width: 200, height: 200)
    static let lampBox = CGSize(width: 120, height: 104)

    private static let data: [String: Any] = {
        guard let url = Bundle.main.url(forResource: "coach-art", withExtension: "json", subdirectory: "shared"),
              let bytes = try? Data(contentsOf: url),
              let value = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any] else { return [:] }
        return value
    }()

    static func coach(_ id: String, mood: String) -> [Layer] {
        let moods = (data["coaches"] as? [String: Any])?[id] as? [String: Any]
        return layers(moods?[mood] ?? moods?["calm"])
    }

    static func lamp(_ state: String) -> [Layer] {
        layers((data["lamps"] as? [String: Any])?[state])
    }

    private static func layers(_ value: Any?) -> [Layer] {
        guard let list = value as? [[String: Any]] else { return [] }
        return list.compactMap { item in
            guard let d = item["d"] as? String, let path = path(d) else { return nil }
            return Layer(path: path, fillHex: item["fill"] as? String, strokeHex: item["stroke"] as? String,
                         width: CGFloat((item["width"] as? NSNumber)?.doubleValue ?? 2), alpha: (item["alpha"] as? NSNumber)?.doubleValue ?? 1)
        }
    }

    /// Absolute M, L, C and Z only (svg-path.mjs writes nothing else); nil for anything unexpected.
    static func path(_ d: String) -> Path? {
        var path = Path()
        var numbers: [CGFloat] = []
        var command: Character?
        var token = ""
        func flushNumber() -> Bool {
            guard !token.isEmpty else { return true }
            guard let value = Double(token) else { return false }
            numbers.append(CGFloat(value))
            token = ""
            return true
        }
        func apply() -> Bool {
            guard let command else { return numbers.isEmpty }
            let n = numbers
            switch command {
            case "M" where n.count == 2: path.move(to: CGPoint(x: n[0], y: n[1]))
            case "L" where n.count == 2: path.addLine(to: CGPoint(x: n[0], y: n[1]))
            case "C" where n.count == 6:
                path.addCurve(to: CGPoint(x: n[4], y: n[5]), control1: CGPoint(x: n[0], y: n[1]), control2: CGPoint(x: n[2], y: n[3]))
            case "Z" where n.isEmpty: path.closeSubpath()
            default: return false
            }
            numbers = []
            return true
        }
        for character in d {
            if "MLCZ".contains(character) {
                guard flushNumber(), apply() else { return nil }
                command = character
            } else if character == " " || character == "," {
                guard flushNumber() else { return nil }
            } else if character == "-" && !token.isEmpty {
                guard flushNumber() else { return nil }
                token = "-"
            } else if character.isASCII && (character.isNumber || character == "." || character == "-") {
                token.append(character)
            } else {
                return nil
            }
        }
        guard flushNumber(), apply() else { return nil }
        return path
    }

    /// "#RRGGBB" or "#RGB" as sRGB components from 0 to 1.
    static func rgb(_ hex: String) -> (red: Double, green: Double, blue: Double)? {
        var digits = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        if digits.count == 3 { digits = digits.map { "\($0)\($0)" }.joined() }
        guard digits.count == 6, let value = UInt32(digits, radix: 16) else { return nil }
        return (Double((value >> 16) & 0xFF) / 255, Double((value >> 8) & 0xFF) / 255, Double(value & 0xFF) / 255)
    }

    static func color(_ hex: String) -> Color? {
        rgb(hex).map { Color(red: $0.red, green: $0.green, blue: $0.blue) }
    }

    static func cgColor(_ hex: String) -> CGColor? {
        rgb(hex).map { CGColor(srgbRed: $0.red, green: $0.green, blue: $0.blue, alpha: 1) }
    }

    /// A coach's face on a round disc in the coach's tint, for notifications. Safe off the main thread.
    static func portrait(coach: String, mood: String, size: CGFloat = 192) -> Data? {
        let info = CoachContent.coach(coach)
        let layers = self.coach(coach, mood: mood)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let image = UIGraphicsImageRenderer(size: CGSize(width: size, height: size), format: format).image { context in
            let cg = context.cgContext
            let disc = CGPath(ellipseIn: CGRect(x: 0, y: 0, width: size, height: size), transform: nil)
            cg.addPath(disc)
            cg.setFillColor(cgColor(info.tint) ?? CGColor(gray: 0.15, alpha: 1))
            cg.fillPath()
            cg.addPath(disc)
            cg.clip()
            cg.scaleBy(x: size / coachBox.width, y: size / coachBox.height)
            for layer in layers {
                cg.saveGState()
                cg.setAlpha(layer.alpha)
                if let fill = layer.fillHex.flatMap(cgColor) {
                    cg.addPath(layer.path.cgPath)
                    cg.setFillColor(fill)
                    cg.fillPath()
                }
                if let stroke = layer.strokeHex.flatMap(cgColor) {
                    cg.addPath(layer.path.cgPath)
                    cg.setStrokeColor(stroke)
                    cg.setLineWidth(layer.width)
                    cg.setLineCap(.round)
                    cg.setLineJoin(.round)
                    cg.strokePath()
                }
                cg.restoreGState()
            }
        }
        return image.pngData()
    }
}

/// One drawing scaled into its frame, centred, keeping its proportions.
private struct ArtShape: Shape {
    let source: Path
    let box: CGSize

    func path(in rect: CGRect) -> Path {
        let scale = min(rect.width / box.width, rect.height / box.height)
        let transform = CGAffineTransform(translationX: rect.minX + (rect.width - box.width * scale) / 2,
                                          y: rect.minY + (rect.height - box.height * scale) / 2).scaledBy(x: scale, y: scale)
        return source.applying(transform)
    }
}

/// A coach at a given mood, as in the page.
struct CoachFigure: View {
    let coach: String
    let mood: String

    var body: some View {
        ScaledArt(layers: CoachArt.coach(coach, mood: mood), box: CoachArt.coachBox)
    }
}

/// The streak lamp: "lit", "ember" or "out".
struct LampFigure: View {
    let state: String

    var body: some View {
        ScaledArt(layers: CoachArt.lamp(state), box: CoachArt.lampBox)
    }
}

/// Draws layers with strokes scaled like the shapes (an SVG stroke width is in drawing units).
struct ScaledArt: View {
    let layers: [CoachArt.Layer]
    let box: CGSize

    var body: some View {
        GeometryReader { proxy in
            let scale = min(proxy.size.width / box.width, proxy.size.height / box.height)
            ZStack {
                ForEach(layers.indices, id: \.self) { index in
                    let layer = layers[index]
                    let shape = ArtShape(source: layer.path, box: box)
                    ZStack {
                        if let fill = layer.fill { shape.fill(fill) }
                        if let stroke = layer.stroke {
                            shape.stroke(stroke, style: StrokeStyle(lineWidth: layer.width * scale, lineCap: .round, lineJoin: .round))
                        }
                    }
                    .opacity(layer.alpha)
                }
            }
        }
        .aspectRatio(box.width / box.height, contentMode: .fit)
        .accessibilityHidden(true)
    }
}
