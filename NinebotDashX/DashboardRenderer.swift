import CoreGraphics
import Foundation
import UIKit

/// Renders 848x480 dashboard frames into CVPixelBuffers for the H.264 encoder,
/// and exposes the latest rendered UIImage for the in-app preview.
final class DashboardRenderer {
    static let width = 848
    static let height = 480

    private var pixelBufferPool: CVPixelBufferPool?
    private var powerFX = PowerFXState()
    private(set) var lastImage: UIImage?
    private let lock = NSLock()
    private var colorSpace = CGColorSpaceCreateDeviceRGB()

    init() {
        let attrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: Self.width,
            kCVPixelBufferHeightKey as String: Self.height,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:]
        ]
        var pool: CVPixelBufferPool?
        CVPixelBufferPoolCreate(nil, nil, attrs as CFDictionary, &pool)
        pixelBufferPool = pool
    }

    func makePixelBuffer() -> CVPixelBuffer? {
        var buffer: CVPixelBuffer?
        guard let pool = pixelBufferPool else { return nil }
        let status = CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
        return status == kCVReturnSuccess ? buffer : nil
    }

    /// Draw one frame; returns the same pixel buffer it drew into.
    @discardableResult
    func render(snapshot: TelemetrySnapshot, theme: DashboardTheme, into pixelBuffer: CVPixelBuffer) -> Bool {
        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return false }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        guard let ctx = CGContext(data: base, width: Self.width, height: Self.height,
                                  bitsPerComponent: 8, bytesPerRow: bytesPerRow,
                                  space: colorSpace,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return false }
        // flip: CG origin is bottom-left in this memory layout; flip so y grows downward
        ctx.translateBy(x: 0, y: CGFloat(Self.height))
        ctx.scaleBy(x: 1, y: -1)
        ctx.textMatrix = .identity
        let canvas = DashCanvas(ctx: ctx, size: CGSize(width: Self.width, height: Self.height))
        ThemeFactory.renderer(for: theme).draw(canvas: canvas, s: snapshot, powerFX: powerFX)
        return true
    }

    /// Preview image for the phone UI (rendered independently at lower cadence).
    func renderPreviewImage(snapshot: TelemetrySnapshot, theme: DashboardTheme) -> UIImage? {
        lock.lock(); defer { lock.unlock() }
        let size = CGSize(width: Self.width, height: Self.height)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let image = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            let canvas = DashCanvas(ctx: ctx.cgContext, size: size)
            ThemeFactory.renderer(for: theme).draw(canvas: canvas, s: snapshot, powerFX: powerFX)
        }
        lastImage = image
        return image
    }
}
