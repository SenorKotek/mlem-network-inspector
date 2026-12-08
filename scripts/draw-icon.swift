import AppKit
import CoreGraphics

let destination = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let space = CGColorSpace(name: CGColorSpace.sRGB)!
func rgba(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) -> CGColor {
    CGColor(colorSpace: space, components: [r, g, b, a])!
}
func path(_ draw: (CGMutablePath) -> Void) -> CGPath {
    let path = CGMutablePath()
    draw(path)
    return path
}
func fill(_ context: CGContext, _ path: CGPath, _ color: CGColor) {
    context.setFillColor(color)
    context.addPath(path)
    context.fillPath()
}
func stroke(_ context: CGContext, _ path: CGPath, _ color: CGColor, _ width: Double) {
    context.setStrokeColor(color)
    context.setLineCap(.round)
    context.setLineJoin(.round)
    context.setLineWidth(width)
    context.addPath(path)
    context.strokePath()
}
func gradient(_ context: CGContext, _ mask: CGPath, _ colors: [CGColor], from: CGPoint, to: CGPoint) {
    let gradient = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: nil)!
    context.saveGState()
    context.addPath(mask)
    context.clip()
    context.drawLinearGradient(gradient, start: from, end: to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    context.restoreGState()
}
let cat = path {
    $0.move(to: CGPoint(x: 242, y: 545))
    $0.addQuadCurve(to: CGPoint(x: 235, y: 779), control: CGPoint(x: 221, y: 664))
    $0.addQuadCurve(to: CGPoint(x: 264, y: 791), control: CGPoint(x: 240, y: 815))
    $0.addLine(to: CGPoint(x: 424, y: 666))
    $0.addQuadCurve(to: CGPoint(x: 600, y: 666), control: CGPoint(x: 512, y: 691))
    $0.addLine(to: CGPoint(x: 760, y: 791))
    $0.addQuadCurve(to: CGPoint(x: 789, y: 779), control: CGPoint(x: 784, y: 815))
    $0.addQuadCurve(to: CGPoint(x: 782, y: 545), control: CGPoint(x: 803, y: 664))
    $0.addQuadCurve(to: CGPoint(x: 812, y: 453), control: CGPoint(x: 813, y: 505))
    $0.addCurve(to: CGPoint(x: 512, y: 280), control1: CGPoint(x: 811, y: 329), control2: CGPoint(x: 648, y: 277))
    $0.addCurve(to: CGPoint(x: 212, y: 453), control1: CGPoint(x: 376, y: 277), control2: CGPoint(x: 213, y: 329))
    $0.addQuadCurve(to: CGPoint(x: 242, y: 545), control: CGPoint(x: 211, y: 505))
    $0.closeSubpath()
}
let violet = rgba(0.13, 0.16, 0.37)
let ice = rgba(0.78, 0.86, 1)
let tile = CGPath(roundedRect: CGRect(x: 58, y: 58, width: 908, height: 908),
                  cornerWidth: 207, cornerHeight: 207, transform: nil)
let lip = path {
    $0.move(to: CGPoint(x: 481, y: 417))
    $0.addQuadCurve(to: CGPoint(x: 512, y: 430), control: CGPoint(x: 501, y: 415))
    $0.addQuadCurve(to: CGPoint(x: 543, y: 417), control: CGPoint(x: 523, y: 415))
}
let tongue = path {
    $0.move(to: CGPoint(x: 499, y: 421))
    $0.addLine(to: CGPoint(x: 545, y: 424))
    $0.addQuadCurve(to: CGPoint(x: 521, y: 376), control: CGPoint(x: 551, y: 363))
    $0.addQuadCurve(to: CGPoint(x: 499, y: 421), control: CGPoint(x: 498, y: 377))
    $0.closeSubpath()
}
try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
var entries: [[String: String]] = []
for logical in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let size = logical * scale
        let cx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        cx.scaleBy(x: Double(size) / 1024, y: Double(size) / 1024)
        cx.saveGState()
        cx.setShadow(offset: CGSize(width: 0, height: -19), blur: 29, color: rgba(0.02, 0.025, 0.09, 0.42))
        fill(cx, tile, violet)
        cx.restoreGState()
        gradient(cx, tile, [rgba(0.32, 0.39, 0.80), rgba(0.18, 0.22, 0.54), rgba(0.08, 0.10, 0.27)],
            from: CGPoint(x: 235, y: 963), to: CGPoint(x: 750, y: 100))
        stroke(cx, CGPath(roundedRect: CGRect(x: 63, y: 63, width: 898, height: 898), cornerWidth: 202,
                         cornerHeight: 202, transform: nil), rgba(0.71, 0.77, 1, 0.30), 8)
        cx.saveGState()
        cx.setShadow(offset: CGSize(width: 0, height: -20), blur: 34, color: rgba(0.01, 0.02, 0.12, 0.55))
        fill(cx, cat, ice)
        cx.restoreGState()
        gradient(cx, cat, [rgba(0.89, 0.94, 1), rgba(0.66, 0.73, 1)],
                 from: CGPoint(x: 397, y: 789), to: CGPoint(x: 625, y: 302))
        for x in [388.0, 636] {
            fill(cx, CGPath(ellipseIn: CGRect(x: x - 30, y: 459, width: 60, height: 75), transform: nil), violet)
        }
        stroke(cx, path {
            $0.move(to: CGPoint(x: 497, y: 458))
            $0.addQuadCurve(to: CGPoint(x: 527, y: 458), control: CGPoint(x: 512, y: 467))
        }, violet, 17)
        fill(cx, tongue, rgba(0.91, 0.42, 0.66))
        stroke(cx, lip, violet, 12)
        let signal = path {
            $0.move(to: CGPoint(x: 389, y: 174))
            $0.addLine(to: CGPoint(x: 460, y: 174))
            $0.addLine(to: CGPoint(x: 496, y: 215))
            $0.addLine(to: CGPoint(x: 535, y: 145))
            $0.addLine(to: CGPoint(x: 565, y: 174))
            $0.addLine(to: CGPoint(x: 635, y: 174))
        }
        stroke(cx, signal, rgba(0.51, 0.82, 0.96), 20)
        let bitmap = NSBitmapImageRep(cgImage: cx.makeImage()!)
        let name = "Mlem-\(logical)@\(scale)x.png"
        try bitmap.representation(using: .png, properties: [:])!.write(to: destination.appendingPathComponent(name))
        entries.append(["idiom": "mac", "scale": "\(scale)x", "size": "\(logical)x\(logical)", "filename": name])
    }
}
let catalog: [String: Any] = ["images": entries, "info": ["author": "xcode", "version": 1]]
try JSONSerialization.data(withJSONObject: catalog, options: [.prettyPrinted, .sortedKeys])
    .write(to: destination.appendingPathComponent("Contents.json"))
