#!/usr/bin/env swift
import AppKit

// Run from the project root. The artwork is defined in a 1024-point canvas
// and rasterized at each icon size to keep the slash sharp in Finder.
typealias Point = CGPoint
func p(_ x: CGFloat, _ y: CGFloat) -> Point { Point(x: x, y: y) }

func color(_ hex: Int, _ alpha: CGFloat = 1) -> CGColor {
    NSColor(srgbRed: CGFloat(hex >> 16) / 255, green: CGFloat(hex >> 8 & 255) / 255,
            blue: CGFloat(hex & 255) / 255, alpha: alpha).cgColor
}

func squircle(inset: CGFloat = 0) -> CGPath {
    let path = NSBezierPath()
    path.move(to: p(512, 100))
    for i in 0..<4 {
        func rotate(_ x: CGFloat, _ y: CGFloat) -> Point {
            [p(x, y), p(1024 - y, x), p(1024 - x, 1024 - y), p(y, 1024 - x)][i]
        }
        path.line(to: rotate(636, 100))
        path.curve(to: rotate(791, 113), controlPoint1: rotate(711, 100), controlPoint2: rotate(753, 100))
        path.curve(to: rotate(911, 233), controlPoint1: rotate(847, 131), controlPoint2: rotate(893, 177))
        path.curve(to: rotate(924, 388), controlPoint1: rotate(924, 271), controlPoint2: rotate(924, 313))
    }
    path.close()
    var transform = CGAffineTransform(translationX: 512, y: 512)
        .scaledBy(x: 1 - inset / 412, y: 1 - inset / 412).translatedBy(x: -512, y: -512)
    return path.cgPath.copy(using: &transform)!
}

// Round only the very tips of the cut metal.
func shape(_ vertices: [Point], trim: CGFloat = 0) -> CGPath {
    let path = CGMutablePath()
    for (index, point) in vertices.enumerated() {
        func toward(_ step: Int) -> Point {
            let next = vertices[(index + step + vertices.count) % vertices.count]
            let dx = next.x - point.x, dy = next.y - point.y
            let t = trim / hypot(dx, dy)
            return p(point.x + dx * t, point.y + dy * t)
        }
        if index == 0 { path.move(to: toward(-1)) } else { path.addLine(to: toward(-1)) }
        path.addQuadCurve(to: toward(1), control: point)
    }
    path.closeSubpath()
    return path
}

let space = CGColorSpace(name: CGColorSpace.sRGB)!
func render(_ size: Int) -> Data {
    let s = CGFloat(size) / 1024
    let c = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.translateBy(x: 0, y: CGFloat(size))
    c.scaleBy(x: s, y: -s)
    func clipped(_ path: CGPath, _ work: () -> Void) {
        c.saveGState()
        c.addPath(path)
        c.clip()
        work()
        c.restoreGState()
    }
    func gradient(_ from: Point, _ to: Point, _ colors: CGColor...) {
        let ramp = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: nil)!
        c.drawLinearGradient(ramp, start: from, end: to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }
    func glow(_ at: Point, _ radius: CGFloat, _ hex: Int, _ alpha: CGFloat) {
        let colors = [color(hex, alpha), color(hex, 0)]
        let ramp = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: nil)!
        c.drawRadialGradient(ramp, startCenter: at, startRadius: 0, endCenter: at, endRadius: radius, options: [])
    }
    func solid(_ path: CGPath, _ fill: CGColor, shadow: CGFloat = 0, y: CGFloat = 0) {
        c.saveGState()
        if shadow > 0 {
            c.setShadow(offset: CGSize(width: 0, height: -y * s), blur: shadow * s, color: color(0x040534, 0.46))
        }
        c.addPath(path)
        c.setFillColor(fill)
        c.fillPath()
        c.restoreGState()
    }

    let tile = squircle()
    solid(tile, color(0x15157B), shadow: 29, y: 14)
    clipped(tile) {
        gradient(p(351, 100), p(610, 918), color(0x467CFC), color(0x253BE8), color(0x231188))
        glow(p(110, 150), 610, 0x36D5FF, 0.72)
        glow(p(957, 750), 510, 0x753AFF, 0.66)
        clipped(shape([p(0, 0), p(762, 0), p(25, 1030), p(0, 1030)])) {
            gradient(p(150, 850), p(450, 80), color(0x0B157F, 0.38), color(0x8AEAFF, 0.14))
        }
        clipped(shape([p(178, 1040), p(894, 40), p(1080, 30), p(367, 1040)])) {
            gradient(p(323, 880), p(730, 203), color(0x5D91FF, 0.24), color(0x1F11A3, 0.12))
        }
        glow(p(369, 898), 405, 0x3167FF, 0.63)
        glow(p(383, 125), 410, 0xE4F5FF, 0.12)
        glow(p(273, 810), 260, 0x4E91FF, 0.31)
        let rim = squircle(inset: 4).copy(strokingWithWidth: 9, lineCap: .round, lineJoin: .round, miterLimit: 1)
        clipped(rim) {
            gradient(p(425, 100), p(610, 920), color(0xFFFFFF, 0.52), color(0xA5D6FF, 0.08), color(0x190962, 0.48))
        }
    }

    // Three chamfered pieces share one optical centre and a 12-point extrusion.
    c.translateBy(x: -12, y: 4)
    let a = p(454, 272), b = p(847, 272), c1 = p(769, 382), d = p(578, 382)
    let e = p(539, 470), f = p(714, 470), g = p(637, 578), h = p(493, 578)
    let i = p(384, 766), j = p(242, 766)
    let mark = CGMutablePath()
    mark.addPath(shape([a, p(596, 272), i, j], trim: 11))
    mark.addPath(shape([p(625, 272), b, c1, d], trim: 11))
    mark.addPath(shape([e, f, g, h], trim: 11))
    var drop = CGAffineTransform(translationX: 0, y: 12)
    let depth = mark.copy(using: &drop)!
    solid(depth, color(0x869CFF), shadow: 44, y: 22)
    for y in stride(from: CGFloat(12) - 1 / s, to: 0, by: -1 / s) {
        var offset = CGAffineTransform(translationX: 0, y: y)
        solid(mark.copy(using: &offset)!, color(0x91ACFF))
    }
    clipped(depth) {
        gradient(p(530, 280), p(500, 772), color(0xB2DCFF), color(0x758BFA), color(0xB4CAFF))
    }
    clipped(mark) {
        gradient(p(450, 272), p(502, 780), color(0xFFFFFB), color(0xF9FAFF), color(0xD3E5FF))
        clipped(shape([a, d, i, j])) {
            gradient(a, j, color(0xDDEBFF), color(0xFFFFFF), color(0xC1D7FF))
        }
        clipped(shape([a, j, p(460, 486)])) {
            gradient(a, j, color(0xFFFFFF), color(0xE7F5FF))
        }
        clipped(shape([d, b, c1])) { gradient(b, d, color(0xFFFFFF), color(0xDAE6FF)) }
        clipped(shape([e, f, h])) {
            gradient(e, g, color(0xFFFFFF), color(0xDBEEFF))
        }
        let edge = mark.copy(strokingWithWidth: 11, lineCap: .round, lineJoin: .round, miterLimit: 1)
        solid(edge, color(0xFFFFFF, 0.45))
    }
    let image = NSBitmapImageRep(cgImage: c.makeImage()!)
    return image.representation(using: .png, properties: [:])!
}

let fm = FileManager.default
let temporary = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
let iconset = temporary.appendingPathComponent("TACTIXForge.iconset")
try fm.createDirectory(at: iconset, withIntermediateDirectories: true)
defer { try? fm.removeItem(at: temporary) }
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let suffix = scale == 2 ? "@2x" : ""
        let file = "icon_\(size)x\(size)\(suffix).png"
        try render(size * scale).write(to: iconset.appendingPathComponent(file))
    }
}
let tool = Process()
tool.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
tool.arguments = ["-c", "icns", "-o", "Support/TACTIXForge.icns", iconset.path]
try tool.run()
tool.waitUntilExit()
if tool.terminationStatus != 0 { throw CocoaError(.fileWriteUnknown) }
