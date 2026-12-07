// Uygulama logosu: Asklepios asası (tıbbın evrensel sembolü), kurum adı içermez.
// Kullanım: swift tools/makelogo.swift app/Resources/logo.png
import AppKit

let S: CGFloat = 1024
let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "logo.png"
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(S), pixelsHigh: Int(S), bitsPerSample: 8,
                           samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                           bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let ctx = NSGraphicsContext.current!.cgContext
let pinkTop = CGColor(red: 0.93, green: 0.16, blue: 0.55, alpha: 1)
let pinkBot = CGColor(red: 0.62, green: 0.02, blue: 0.33, alpha: 1)
let white = CGColor(red: 1, green: 1, blue: 1, alpha: 1)

// Zemin: gradyanlı daire
let inset: CGFloat = 40
let circle = CGRect(x: inset, y: inset, width: S - 2 * inset, height: S - 2 * inset)
ctx.saveGState()
ctx.addEllipse(in: circle); ctx.clip()
let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [pinkTop, pinkBot] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(grad, start: CGPoint(x: S / 2, y: S - inset), end: CGPoint(x: S / 2, y: inset), options: [])
ctx.restoreGState()

// İç halka
ctx.setStrokeColor(white.copy(alpha: 0.85)!)
ctx.setLineWidth(14)
ctx.strokeEllipse(in: circle.insetBy(dx: 46, dy: 46))

let cx = S / 2
let top: CGFloat = 800, bottom: CGFloat = 225

// Asa
ctx.setLineCap(.round)
ctx.setStrokeColor(white)
ctx.setLineWidth(40)
ctx.move(to: CGPoint(x: cx, y: bottom)); ctx.addLine(to: CGPoint(x: cx, y: top))
ctx.strokePath()
// Asanın tepesi
ctx.setFillColor(white)
ctx.fillEllipse(in: CGRect(x: cx - 34, y: top - 10, width: 68, height: 68))

// Yılan: asaya sarılan S eğrisi (aşağıdan yukarı), gölge için koyu dış çizgi
let snake = CGMutablePath()
snake.move(to: CGPoint(x: cx + 30, y: 265))
snake.addCurve(to: CGPoint(x: cx - 10, y: 420), control1: CGPoint(x: cx + 165, y: 300), control2: CGPoint(x: cx + 150, y: 400))
snake.addCurve(to: CGPoint(x: cx + 10, y: 560), control1: CGPoint(x: cx - 170, y: 440), control2: CGPoint(x: cx - 160, y: 545))
snake.addCurve(to: CGPoint(x: cx + 40, y: 690), control1: CGPoint(x: cx + 165, y: 575), control2: CGPoint(x: cx + 160, y: 665))
snake.addCurve(to: CGPoint(x: cx - 70, y: 735), control1: CGPoint(x: cx - 20, y: 705), control2: CGPoint(x: cx - 55, y: 712))
ctx.addPath(snake)
ctx.setStrokeColor(pinkBot)
ctx.setLineWidth(56)
ctx.strokePath()
ctx.addPath(snake)
ctx.setStrokeColor(white)
ctx.setLineWidth(34)
ctx.strokePath()
// Baş
ctx.saveGState()
ctx.translateBy(x: cx - 88, y: 742)
ctx.rotate(by: 0.35)
ctx.setFillColor(pinkBot)
ctx.fillEllipse(in: CGRect(x: -46, y: -33, width: 92, height: 66))
ctx.setFillColor(white)
ctx.fillEllipse(in: CGRect(x: -38, y: -25, width: 76, height: 50))
ctx.setFillColor(pinkBot)
ctx.fillEllipse(in: CGRect(x: -18, y: 2, width: 11, height: 11))
ctx.restoreGState()

NSGraphicsContext.current = nil
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
print("logo:", out)
