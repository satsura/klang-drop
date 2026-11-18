import AppKit
import CoreImage
import ImageIO
import SwiftUI

/// A cover, prepared once off the main thread: sharp, small, blurred for the background, and
/// its colour for the accents.
struct Art {
    let image: NSImage
    let thumb: NSImage
    let blurred: NSImage
    let accent: Color
    let accentNS: NSColor
}

@MainActor
final class Artwork: ObservableObject {
    static let shared = Artwork()
    @Published private(set) var cache: [URL: Art] = [:]
    private var loading = Set<URL>()

    func art(_ url: URL?) -> Art? {
        guard let url else { return nil }
        if let a = cache[url] { return a }
        load(url)
        return nil
    }

    func load(_ url: URL) {
        guard cache[url] == nil, loading.insert(url).inserted else { return }
        Task.detached(priority: .userInitiated) {
            let made = Self.make(url)
            await MainActor.run {
                self.loading.remove(url)
                guard let (big, small, blur, color) = made else { return }
                let size = { (c: CGImage) in NSSize(width: c.width, height: c.height) }
                self.cache[url] = Art(image: NSImage(cgImage: big, size: size(big)),
                                      thumb: NSImage(cgImage: small, size: size(small)),
                                      blurred: NSImage(cgImage: blur, size: size(blur)),
                                      accent: Color(nsColor: color), accentNS: color)
            }
        }
    }

    nonisolated private static let context = CIContext(options: [.useSoftwareRenderer: false])

    nonisolated private static func make(_ url: URL) -> (CGImage, CGImage, CGImage, NSColor)? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        func thumb(_ px: Int) -> CGImage? {
            CGImageSourceCreateThumbnailAtIndex(src, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: px,
                kCGImageSourceCreateThumbnailWithTransform: true,
            ] as CFDictionary)
        }
        guard let big = thumb(900), let small = thumb(120), let tiny = thumb(64) else { return nil }

        // Background: the cover spread out and blurred heavily.
        let ci = CIImage(cgImage: tiny).clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: 9])
            .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 1.35, kCIInputBrightnessKey: -0.05])
            .cropped(to: CGRect(x: 0, y: 0, width: tiny.width, height: tiny.height))
        guard let blur = context.createCGImage(ci, from: ci.extent) else { return nil }

        // Accent: the average colour, made vivid and light enough to read on a dark background.
        var px = [UInt8](repeating: 0, count: 4)
        let avg = CIImage(cgImage: tiny).applyingFilter("CIAreaAverage", parameters: [kCIInputExtentKey: CIVector(cgRect: CGRect(x: 0, y: 0, width: tiny.width, height: tiny.height))])
        context.render(avg, toBitmap: &px, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
        let base = NSColor(red: CGFloat(px[0]) / 255, green: CGFloat(px[1]) / 255, blue: CGFloat(px[2]) / 255, alpha: 1)
        return (big, small, blur, vivid(base))
    }

    nonisolated static func vivid(_ c: NSColor) -> NSColor {
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        (c.usingColorSpace(.deviceRGB) ?? c).getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        // Grey covers get the app's teal.
        if s < 0.12 { return NSColor(red: 0.2, green: 0.85, blue: 0.7, alpha: 1) }
        return NSColor(hue: h, saturation: min(1, max(0.55, s * 1.4)), brightness: max(0.85, b), alpha: 1)
    }

    static let fallbackAccent = Color(red: 0.2, green: 0.85, blue: 0.7)
}
