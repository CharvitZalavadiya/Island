import AppKit
import SwiftUI
import Testing
@testable import IslandUI

// TEMPORARY: prints what the test machine draws, to calibrate the picture-reading tests. Deleted again afterwards.
@MainActor
private func sample<V: View>(_ v: V) -> String {
    let view = NSHostingView(rootView: v.frame(width: 100, height: 100).background(Color.black).preferredColorScheme(.dark))
    view.frame = CGRect(x: 0, y: 0, width: 100, height: 100)
    let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = view
    window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
    window.orderFront(nil)
    for _ in 0..<3 { view.needsLayout = true; view.layoutSubtreeIfNeeded(); view.displayIfNeeded() }
    let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
    view.cacheDisplay(in: view.bounds, to: rep)
    let c = rep.colorAt(x: rep.pixelsWide / 2, y: rep.pixelsHigh / 2)?.usingColorSpace(.sRGB)
    let raw = rep.bitmapData.map { p -> String in
        let i = (rep.pixelsHigh / 2) * rep.bytesPerRow + (rep.pixelsWide / 2) * rep.samplesPerPixel
        return "\(p[i]),\(p[i + 1]),\(p[i + 2])"
    } ?? "?"
    let out = "raw=\(raw) srgb=\(String(format: "%.1f", (c?.redComponent ?? -1) * 255)) cs=\(rep.colorSpace.localizedName ?? "?") scale=\(window.backingScaleFactor) winCS=\(window.colorSpace?.localizedName ?? "nil")"
    window.close()
    return out
}

@Test @MainActor func zzCIDiagnosticSwatches() {
    let v = ProcessInfo.processInfo.operatingSystemVersionString
    print("CIDIAG os=\(v)")
    print("CIDIAG white.0.07: \(sample(Color.white.opacity(0.07)))")
    print("CIDIAG white.0.05: \(sample(Color.white.opacity(0.05)))")
    print("CIDIAG white.0.14 over .07: \(sample(Color.white.opacity(0.14).background(Color.white.opacity(0.07))))")
    print("CIDIAG solid .13: \(sample(Color(white: 0.13)))")
    print("CIDIAG solid .50: \(sample(Color(white: 0.5)))")
}

@Test @MainActor func zzCIDiagnosticLevels() {
    print("CIDIAG levels card=\(RenderLevels.card) finished=\(RenderLevels.finished) pill=\(RenderLevels.pill) tol=\(RenderLevels.rowTolerance)")
}

@Test @MainActor func zzCIDiagnosticFlipped() {
    let view = NSHostingView(rootView: Color.red.frame(width: 50, height: 50))
    print("CIDIAG NSHostingView.isFlipped=\(view.isFlipped)")
}
