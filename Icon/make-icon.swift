import AppKit
// PageFall icon (Muse-inspired: light squircle, one bold idea): three pages falling and swaying,
// fading like a motion trail; the front one is a red comic page. Usage: swift make-icon.swift out.png
let N = 1024.0
let cs = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: Int(N), height: Int(N), bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
func c(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) -> CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: a) }
func grad(_ cols: [CGColor]) -> CGGradient { CGGradient(colorsSpace: cs, colors: cols as CFArray, locations: nil)! }

let inkLight = c(0.40, 0.38, 0.62), inkDeep = c(0.07, 0.07, 0.13)
let redLight = c(0.98, 0.42, 0.34), redDeep = c(0.82, 0.13, 0.17)

func fill(_ path: CGPath, _ cols: [CGColor], from: CGPoint, to: CGPoint, shadow: Double = 0.22) {
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 22, color: c(0, 0, 0, shadow))
    ctx.beginTransparencyLayer(auxiliaryInfo: nil)
    ctx.addPath(path); ctx.clip()
    ctx.drawLinearGradient(grad(cols), start: from, end: to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    ctx.endTransparencyLayer()
    ctx.restoreGState()
}

// MARK: paper squircle (Big Sur grid: 824 body, 100 margin)
let body = CGRect(x: 100, y: 100, width: 824, height: 824)
let shape = NSBezierPath(roundedRect: body, xRadius: 185, yRadius: 185).cgPath
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: c(0, 0, 0, 0.28))
ctx.addPath(shape); ctx.setFillColor(c(0.96, 0.95, 0.92)); ctx.fillPath()
ctx.restoreGState()
ctx.saveGState()
ctx.addPath(shape); ctx.clip()
ctx.drawLinearGradient(grad([c(0.995, 0.99, 0.975), c(0.925, 0.915, 0.89)]),
                       start: CGPoint(x: 0, y: 924), end: CGPoint(x: 0, y: 100), options: [])

do {
    // Three pages falling, swaying side to side; earlier positions fade like a motion trail.
    // Each page has a folded corner so it reads as paper, not a card.
    func pagePath(_ t: CGAffineTransform) -> (page: CGPath, fold: CGPath) {
        let w = 120.0, h = 160.0, r = 26.0, f = 72.0
        let p = CGMutablePath()
        p.move(to: CGPoint(x: -w + r, y: -h), transform: t)
        p.addArc(tangent1End: CGPoint(x: w, y: -h), tangent2End: CGPoint(x: w, y: h), radius: r, transform: t)
        p.addLine(to: CGPoint(x: w, y: h - f), transform: t)
        p.addLine(to: CGPoint(x: w - f, y: h), transform: t)
        p.addArc(tangent1End: CGPoint(x: -w, y: h), tangent2End: CGPoint(x: -w, y: -h), radius: r, transform: t)
        p.addArc(tangent1End: CGPoint(x: -w, y: -h), tangent2End: CGPoint(x: w, y: -h), radius: r, transform: t)
        p.closeSubpath()
        let fold = CGMutablePath()
        fold.move(to: CGPoint(x: w - f, y: h), transform: t)
        fold.addLine(to: CGPoint(x: w - f + 8, y: h - f + 8), transform: t)
        fold.addLine(to: CGPoint(x: w, y: h - f), transform: t)
        fold.closeSubpath()
        return (p, fold)
    }
    let pages: [(x: Double, y: Double, deg: Double, cols: [CGColor], alpha: Double)] = [
        (330, 690, -22, [inkLight, c(0.30, 0.29, 0.48)], 0.35),
        (600, 500, 14, [inkLight, inkDeep], 0.7),
        (430, 300, -6, [redLight, redDeep], 1),
    ]
    for p in pages {
        let t = CGAffineTransform(translationX: p.x, y: p.y).rotated(by: p.deg * .pi / 180)
        let (page, fold) = pagePath(t)
        ctx.saveGState()
        ctx.setAlpha(p.alpha)
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        fill(page, p.cols, from: CGPoint(x: p.x - 120, y: p.y + 160), to: CGPoint(x: p.x + 120, y: p.y - 160), shadow: 0.25)
        ctx.addPath(fold); ctx.setFillColor(c(1, 1, 1, 0.45)); ctx.fillPath()
        if p.alpha == 1 {   // front page: comic panel layout, so it reads as manga, not a document
            for r in [CGRect(x: -88, y: 34, width: 120, height: 92), CGRect(x: -88, y: -126, width: 80, height: 144),
                      CGRect(x: 8, y: -126, width: 80, height: 144)] {
                var tt = t
                ctx.addPath(CGPath(roundedRect: r, cornerWidth: 8, cornerHeight: 8, transform: &tt))
            }
            ctx.setStrokeColor(c(1, 1, 1, 0.7)); ctx.setLineWidth(10); ctx.strokePath()
        }
        ctx.endTransparencyLayer()
        ctx.restoreGState()
    }
}
ctx.restoreGState()

let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
