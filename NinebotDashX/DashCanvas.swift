import CoreGraphics
import CoreText
import Foundation
import UIKit

/// Immediate-mode canvas abstraction so themes do not care whether they paint
/// into a CGContext (VideoToolbox input) or a SwiftUI Canvas preview.
final class DashCanvas {
    let ctx: CGContext
    let size: CGSize

    init(ctx: CGContext, size: CGSize) {
        self.ctx = ctx
        self.size = size
    }

    func fill(_ rect: CGRect, color: UIColor) {
        ctx.setFillColor(color.cgColor)
        ctx.fill(rect)
    }

    func fillPath(_ path: CGPath, color: UIColor) {
        ctx.saveGState()
        ctx.addPath(path)
        ctx.setFillColor(color.cgColor)
        ctx.fillPath()
        ctx.restoreGState()
    }

    func strokePath(_ path: CGPath, color: UIColor, width: CGFloat, cap: CGLineCap = .butt) {
        ctx.saveGState()
        ctx.addPath(path)
        ctx.setStrokeColor(color.cgColor)
        ctx.setLineWidth(width)
        ctx.setLineCap(cap)
        ctx.strokePath()
        ctx.restoreGState()
    }

    /// Arc in degrees, 0 = 12 o'clock, positive clockwise.
    func arc(center: CGPoint, radius: CGFloat, startDeg: CGFloat, endDeg: CGFloat,
             color: UIColor, width: CGFloat, cap: CGLineCap = .butt) {
        ctx.saveGState()
        ctx.setStrokeColor(color.cgColor)
        ctx.setLineWidth(width)
        ctx.setLineCap(cap)
        // CGContext angles: radians, 0 = 3 o'clock, clockwise in flipped space
        let s = (startDeg - 90) * .pi / 180
        let e = (endDeg - 90) * .pi / 180
        ctx.addArc(center: center, radius: radius, startAngle: s, endAngle: e, clockwise: false)
        ctx.strokePath()
        ctx.restoreGState()
    }

    func text(_ string: String, at point: CGPoint, font: UIFont, color: UIColor,
              align: NSTextAlignment = .left, maxWidth: CGFloat? = nil, shadow: UIColor? = nil) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = align
        paragraph.lineBreakMode = .byClipping
        var attrs: [NSAttributedString.Key: Any] = [
            .font: font, .foregroundColor: color, .paragraphStyle: paragraph
        ]
        if let shadow {
            let sh = NSShadow()
            sh.shadowColor = shadow
            sh.shadowBlurRadius = 6
            sh.shadowOffset = .zero
            attrs[.shadow] = sh
        }
        let width = maxWidth ?? (size.width - point.x)
        string.draw(with: CGRect(x: point.x, y: point.y, width: width, height: font.lineHeight * 1.4),
                    options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attrs, context: nil)
    }

    func centeredText(_ string: String, centerX: CGFloat, y: CGFloat, font: UIFont, color: UIColor, shadow: UIColor? = nil) {
        let attrs: [NSAttributedString.Key: Any] = [.font: font]
        let w = (string as NSString).size(withAttributes: attrs).width
        text(string, at: CGPoint(x: centerX - w / 2, y: y), font: font, color: color, shadow: shadow)
    }

    func roundedRect(_ rect: CGRect, radius: CGFloat, fill: UIColor) {
        let path = UIBezierPath(roundedRect: rect, cornerRadius: radius).cgPath
        fillPath(path, color: fill)
    }

    func roundedRectStroke(_ rect: CGRect, radius: CGFloat, color: UIColor, width: CGFloat) {
        let path = UIBezierPath(roundedRect: rect, cornerRadius: radius).cgPath
        strokePath(path, color: color, width: width)
    }

    static func italicFont(_ size: CGFloat, weight: UIFont.Weight = .black) -> UIFont {
        let base = UIFont.systemFont(ofSize: size, weight: weight)
        guard let italic = UIFont(descriptor: base.fontDescriptor.withSymbolicTraits(.traitItalic) ?? base.fontDescriptor, size: size) as UIFont? else {
            return base
        }
        return italic
    }

    static func monoFont(_ size: CGFloat, weight: UIFont.Weight = .semibold) -> UIFont {
        UIFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
    }
}
