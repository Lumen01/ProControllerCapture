import AppKit

enum CaptureStatusIcon {
    static func image(captureEnabled: Bool, recording: Bool) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }

            context.saveGState()
            context.beginTransparencyLayer(auxiliaryInfo: nil)
            context.setFillColor(gray: 0, alpha: 1)
            context.setStrokeColor(gray: 0, alpha: 1)
            context.setLineCap(.round)
            context.setLineJoin(.round)

            let frame = CGMutablePath()
            frame.addLines(between: [CGPoint(x: 1.5, y: 5.5), CGPoint(x: 1.5, y: 2), CGPoint(x: 5, y: 2)])
            frame.addLines(between: [CGPoint(x: 13, y: 2), CGPoint(x: 16.5, y: 2), CGPoint(x: 16.5, y: 5.5)])
            frame.addLines(between: [CGPoint(x: 1.5, y: 12.5), CGPoint(x: 1.5, y: 16), CGPoint(x: 5, y: 16)])
            frame.addLines(between: [CGPoint(x: 13, y: 16), CGPoint(x: 16.5, y: 16), CGPoint(x: 16.5, y: 12.5)])
            context.setLineWidth(1.3)
            context.addPath(frame)
            context.strokePath()

            if recording {
                context.fillEllipse(in: CGRect(x: 5.5, y: 5.5, width: 7, height: 7))
            } else {
                drawController(in: context)
                if !captureEnabled {
                    let slash = [CGPoint(x: 4.75, y: 4.25), CGPoint(x: 13.25, y: 13.75)]
                    context.setBlendMode(.clear)
                    context.setLineWidth(3)
                    context.strokeLineSegments(between: slash)
                    context.setBlendMode(.normal)
                    context.setLineWidth(1.35)
                    context.strokeLineSegments(between: slash)
                }
            }

            context.endTransparencyLayer()
            context.restoreGState()
            return true
        }
        image.isTemplate = true
        return image
    }

    private static func drawController(in context: CGContext) {
        let body = CGMutablePath()
        body.move(to: CGPoint(x: 6, y: 5.5))
        body.addLine(to: CGPoint(x: 12, y: 5.5))
        body.addQuadCurve(to: CGPoint(x: 14, y: 7.3), control: CGPoint(x: 13.6, y: 5.5))
        body.addLine(to: CGPoint(x: 14.9, y: 11.1))
        body.addCurve(to: CGPoint(x: 13.1, y: 13.1), control1: CGPoint(x: 15.4, y: 13), control2: CGPoint(x: 14.3, y: 14.2))
        body.addLine(to: CGPoint(x: 11.5, y: 11.5))
        body.addLine(to: CGPoint(x: 6.5, y: 11.5))
        body.addLine(to: CGPoint(x: 4.9, y: 13.1))
        body.addCurve(to: CGPoint(x: 3.1, y: 11.1), control1: CGPoint(x: 3.7, y: 14.2), control2: CGPoint(x: 2.6, y: 13))
        body.addLine(to: CGPoint(x: 4, y: 7.3))
        body.addQuadCurve(to: CGPoint(x: 6, y: 5.5), control: CGPoint(x: 4.4, y: 5.5))
        body.closeSubpath()
        context.addPath(body)
        context.fillPath()

        context.setBlendMode(.clear)
        context.fill([
            CGRect(x: 5.75, y: 7, width: 1, height: 3.25),
            CGRect(x: 4.625, y: 8.125, width: 3.25, height: 1)
        ])
        for center in [CGPoint(x: 11.75, y: 7.25), CGPoint(x: 11.75, y: 10),
                       CGPoint(x: 10.375, y: 8.625), CGPoint(x: 13.125, y: 8.625)] {
            context.fillEllipse(in: CGRect(x: center.x - 0.52, y: center.y - 0.52, width: 1.04, height: 1.04))
        }
        context.setBlendMode(.normal)
    }
}
