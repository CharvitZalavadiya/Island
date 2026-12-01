import AppKit
import SwiftUI

/// The greys the picture-reading tests look for, measured on the machine the tests run on.
///
/// A translucent white over black is drawn as a slightly different grey on different Macs and macOS versions (a card's
/// `white.opacity(0.07)` came out as 18/255 on one and 15/255 on the CI runner), so a test that asks for "0.071" finds nothing
/// there. These draw the very same fills in a window that is never on screen, and read the grey back.
enum RenderLevels {
    /// A card's background (`Color.white.opacity(0.07)` on the black page).
    static let card: CGFloat = measure(Color.white.opacity(0.07))
    /// A finished turn's row (`Color.white.opacity(0.05)`).
    static let finished: CGFloat = measure(Color.white.opacity(0.05))
    /// A plain pill button on a card (`white.opacity(0.14)` over the card's `white.opacity(0.07)`).
    static let pill: CGFloat = measure(Color.white.opacity(0.14).background(Color.white.opacity(0.07)))
    /// How far from the card's or the finished row's grey a patch may be and still count as that one: under half the gap
    /// between the two, so no patch is both.
    static var rowTolerance: CGFloat { max(0.003, min(0.012, abs(card - finished) * 0.45)) }

    private static func measure<V: View>(_ content: V) -> CGFloat {
        MainActor.assumeIsolated {
            let view = NSHostingView(rootView: content.frame(width: 100, height: 100).background(Color.black).preferredColorScheme(.dark))
            view.frame = CGRect(x: 0, y: 0, width: 100, height: 100)
            let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = view
            window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
            window.orderFront(nil)
            defer { window.close() }
            for _ in 0..<3 {
                view.needsLayout = true
                view.layoutSubtreeIfNeeded()
                view.displayIfNeeded()
                window.displayIfNeeded()
            }
            guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return 0 }
            view.cacheDisplay(in: view.bounds, to: rep)
            guard let data = rep.bitmapData else { return 0 }
            let i = (rep.pixelsHigh / 2) * rep.bytesPerRow + (rep.pixelsWide / 2) * rep.samplesPerPixel
            return (CGFloat(data[i]) + CGFloat(data[i + 1]) + CGFloat(data[i + 2])) / 3 / 255
        }
    }
}
