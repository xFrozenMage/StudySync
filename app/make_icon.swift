import AppKit
import Foundation

let size = 1024.0
let image = NSImage(size: NSSize(width: size, height: size))
image.lockFocus()

// App-Icon: abgerundetes Quadrat, blauer Verlauf, weißes Download-Symbol
let rect = NSRect(x: 0, y: 0, width: size, height: size)
let radius = 185.0
let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)

let gradient = NSGradient(colors: [
    NSColor(calibratedRed: 0.13, green: 0.46, blue: 0.95, alpha: 1.0),
    NSColor(calibratedRed: 0.06, green: 0.18, blue: 0.72, alpha: 1.0),
])!
gradient.draw(in: path, angle: -70)

// Dezenter Glanz oben
NSColor(calibratedWhite: 1.0, alpha: 0.12).setFill()
NSBezierPath(ovalIn: NSRect(x: -160, y: 640, width: 1250, height: 560)).fill()

// Weißes Ring-Symbol als Download-Pfeil
let center = NSPoint(x: 512, y: 470)
let ring = NSBezierPath()
ring.appendArc(withCenter: center, radius: 195, startAngle: 0, endAngle: 360)
ring.lineWidth = 85
ring.lineCapStyle = .round
NSColor.white.setStroke()
ring.stroke()

// Pfeil nach unten (in die Wanne zeigend)
let arrow = NSBezierPath()
arrow.lineCapStyle = .round
arrow.lineJoinStyle = .round
arrow.lineWidth = 85
// Schaft
arrow.move(to: NSPoint(x: 512, y: 640))
arrow.line(to: NSPoint(x: 512, y: 360))
// Spitze (nach unten)
arrow.move(to: NSPoint(x: 512, y: 360))
arrow.line(to: NSPoint(x: 405, y: 465))
arrow.move(to: NSPoint(x: 512, y: 360))
arrow.line(to: NSPoint(x: 619, y: 465))
NSColor.white.setStroke()
arrow.stroke()
// Wanne
let tray = NSBezierPath()
tray.lineWidth = 85
tray.lineCapStyle = .round
tray.move(to: NSPoint(x: 285, y: 300))
tray.line(to: NSPoint(x: 285, y: 365))
tray.line(to: NSPoint(x: 739, y: 365))
tray.line(to: NSPoint(x: 739, y: 300))
NSColor.white.setStroke()
tray.stroke()

image.unlockFocus()

// PNG exportieren
guard let tiff = image.tiffRepresentation,
      let rep = NSBitmapImageRep(data: tiff),
      let png = rep.representation(using: .png, properties: [:]) else {
    fatalError("PNG-Export fehlgeschlagen")
}
let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.png")
try png.write(to: out)
print("Icon geschrieben: \(out.path)")