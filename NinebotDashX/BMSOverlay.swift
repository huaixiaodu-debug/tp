import CoreImage
import UIKit

/// Renders the ANT BMS card into a bitmap once per changed text.
/// The same bitmap is composited into the dashboard video and shown in-app.
final class BMSOverlayPresenter {
    private var cachedText: String?
    private(set) var cachedImage: CGImage?
    private(set) var cachedConfiguration: ANTBMSCardConfiguration?

    /// Returns the current card image when it changed since the last call, else nil.
    @discardableResult
    func update(enabled: Bool, reading: ANTBMSReading?, status: String,
                configuration: ANTBMSCardConfiguration) -> (image: CGImage?, configuration: ANTBMSCardConfiguration, changed: Bool) {
        guard enabled else {
            let wasVisible = cachedText != nil
            cachedText = nil; cachedImage = nil; cachedConfiguration = nil
            return (nil, configuration, wasVisible)
        }
        let text: String
        if let reading {
            text = configuration.lines(for: reading).joined(separator: "\n")
        } else {
            text = "ANT BMS · 无实时数据\n" + (status.contains("过期") || status.contains("断开") || status.contains("重连")
                ? "连接失联，等待恢复" : "等待电池数据")
        }
        let changed = text != cachedText || cachedConfiguration != configuration
        if changed {
            cachedImage = Self.render(text, alarm: reading?.hasAlarm == true, background: configuration.background)
            cachedText = text
            cachedConfiguration = configuration
        }
        return (cachedImage, configuration, changed)
    }

    static func render(_ text: String, alarm: Bool, background: ANTBMSCardConfiguration.Background) -> CGImage? {
        let lineCount = min(2, max(1, text.components(separatedBy: "\n").count))
        let size = CGSize(width: 640, height: lineCount == 1 ? 72 : 122)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            UIColor.black.withAlphaComponent(background.opacity).setFill()
            UIBezierPath(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: 16).fill()
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineBreakMode = .byTruncatingTail
            let color: UIColor = alarm ? .systemOrange : .white
            for (index, line) in text.components(separatedBy: "\n").prefix(2).enumerated() {
                let baseFont = UIFont.monospacedDigitSystemFont(ofSize: 36, weight: .semibold)
                let width = (line as NSString).size(withAttributes: [.font: baseFont]).width
                let font = UIFont.monospacedDigitSystemFont(ofSize: min(36, max(18, 36 * 604 / max(1, width))), weight: .semibold)
                (line as NSString).draw(in: CGRect(x: 18, y: CGFloat(12 + index * 50), width: 604, height: 48), withAttributes: [
                    .font: font, .foregroundColor: color, .paragraphStyle: paragraph
                ])
            }
        }.cgImage
    }
}
