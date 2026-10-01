// Génère Resources/AppIcon.icns : invite de terminal verte et étincelles « propre ».
// Usage : swift scripts/make-icon.swift (depuis la racine du projet)
import AppKit

let mint = NSColor(red: 0.35, green: 0.95, blue: 0.48, alpha: 1)
let amber = NSColor(red: 0.96, green: 0.72, blue: 0.31, alpha: 1)

func sparkle(center: NSPoint, radius: CGFloat) -> NSBezierPath {
    let path = NSBezierPath()
    let inner = radius * 0.22
    for index in 0..<8 {
        let angle = CGFloat(index) * .pi / 4 + .pi / 2
        let length = index.isMultiple(of: 2) ? radius : inner
        let point = NSPoint(x: center.x + cos(angle) * length, y: center.y + sin(angle) * length)
        index == 0 ? path.move(to: point) : path.line(to: point)
    }
    path.close()
    return path
}

/// Dessine l’icône dans un repère de 1024 × 1024 (grille des icônes macOS).
func drawIcon() {
    let tile = NSRect(x: 100, y: 100, width: 824, height: 824)
    let shape = NSBezierPath(roundedRect: tile, xRadius: 185, yRadius: 185)

    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.45)
    shadow.shadowOffset = NSSize(width: 0, height: -14)
    shadow.shadowBlurRadius = 28
    shadow.set()
    NSColor.black.setFill()
    shape.fill()
    NSGraphicsContext.restoreGraphicsState()

    NSGradient(colors: [
        NSColor(red: 0.10, green: 0.18, blue: 0.12, alpha: 1),
        NSColor(red: 0.02, green: 0.045, blue: 0.035, alpha: 1)
    ])!.draw(in: shape, angle: -90)

    // Lignes de balayage discrètes, façon écran de terminal.
    NSGraphicsContext.saveGraphicsState()
    shape.addClip()
    mint.withAlphaComponent(0.035).setFill()
    for y in stride(from: tile.minY, to: tile.maxY, by: 18) {
        NSRect(x: tile.minX, y: y, width: tile.width, height: 6).fill()
    }
    NSGraphicsContext.restoreGraphicsState()

    mint.withAlphaComponent(0.28).setStroke()
    let border = NSBezierPath(roundedRect: tile.insetBy(dx: 5, dy: 5), xRadius: 180, yRadius: 180)
    border.lineWidth = 6
    border.stroke()

    // Invite « > _ » avec halo.
    NSGraphicsContext.saveGraphicsState()
    let glow = NSShadow()
    glow.shadowColor = mint.withAlphaComponent(0.75)
    glow.shadowBlurRadius = 40
    glow.set()
    let chevron = NSBezierPath()
    chevron.move(to: NSPoint(x: 260, y: 640))
    chevron.line(to: NSPoint(x: 445, y: 490))
    chevron.line(to: NSPoint(x: 260, y: 340))
    chevron.lineWidth = 78
    chevron.lineCapStyle = .round
    chevron.lineJoinStyle = .round
    mint.setStroke()
    chevron.stroke()
    mint.setFill()
    NSBezierPath(roundedRect: NSRect(x: 505, y: 315, width: 240, height: 70), xRadius: 18, yRadius: 18).fill()
    NSGraphicsContext.restoreGraphicsState()

    // Étincelles : le Mac est propre.
    amber.setFill()
    sparkle(center: NSPoint(x: 700, y: 700), radius: 92).fill()
    mint.withAlphaComponent(0.9).setFill()
    sparkle(center: NSPoint(x: 800, y: 560), radius: 46).fill()
    amber.withAlphaComponent(0.8).setFill()
    sparkle(center: NSPoint(x: 590, y: 790), radius: 34).fill()
}

func png(pixels: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    let context = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = context
    context.imageInterpolation = .high
    let scale = CGFloat(pixels) / 1024
    context.cgContext.scaleBy(x: scale, y: scale)
    drawIcon()
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let manager = FileManager.default
let root = URL(fileURLWithPath: manager.currentDirectoryPath)
let iconset = manager.temporaryDirectory.appendingPathComponent("AppIcon.iconset")
try? manager.removeItem(at: iconset)
try manager.createDirectory(at: iconset, withIntermediateDirectories: true)
for points in [16, 32, 128, 256, 512] {
    try png(pixels: points).write(to: iconset.appendingPathComponent("icon_\(points)x\(points).png"))
    try png(pixels: points * 2).write(to: iconset.appendingPathComponent("icon_\(points)x\(points)@2x.png"))
}
let resources = root.appendingPathComponent("Resources")
try manager.createDirectory(at: resources, withIntermediateDirectories: true)
try png(pixels: 1024).write(to: resources.appendingPathComponent("AppIcon-1024.png"))

let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", iconset.path, "-o", resources.appendingPathComponent("AppIcon.icns").path]
try iconutil.run()
iconutil.waitUntilExit()
print(iconutil.terminationStatus == 0 ? "Icône générée : Resources/AppIcon.icns" : "Échec d’iconutil")
