import AppKit
import Foundation

/// Puts a window over the Mac's lock screen. macOS has no public way to do it, so this uses the private SkyLight calls the window
/// server itself offers: a new "space" that is shown above the lock screen, and the window moved into it. The calls are looked up by
/// name when needed, so if a macOS update takes one away, `init` is nil and nothing is drawn (the app still runs).
@MainActor
final class LockScreenSpace {
    private typealias MainConnection = @convention(c) () -> Int32
    private typealias CreateSpace = @convention(c) (Int32, Int32, Int32) -> Int32
    private typealias SetLevel = @convention(c) (Int32, Int32, Int32) -> Int32
    private typealias SpacesCall = @convention(c) (Int32, CFArray) -> Void
    private typealias AddWindows = @convention(c) (Int32, Int32, CFArray, Int32) -> Void
    private typealias DestroySpace = @convention(c) (Int32, Int32) -> Void

    private let connection: Int32
    private let create: CreateSpace
    private let setLevel: SetLevel
    private let show: SpacesCall
    private let hide: SpacesCall
    private let addWindows: AddWindows
    private let destroySpace: DestroySpace
    private var space: Int32?

    /// Above the lock screen's own windows.
    private static let level: Int32 = 400

    init?() {
        guard let library = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_NOW),
            let main = dlsym(library, "SLSMainConnectionID"), let create = dlsym(library, "SLSSpaceCreate"),
            let level = dlsym(library, "SLSSpaceSetAbsoluteLevel"), let show = dlsym(library, "SLSShowSpaces"),
            let hide = dlsym(library, "SLSHideSpaces"), let add = dlsym(library, "SLSSpaceAddWindowsAndRemoveFromSpaces"),
            let destroy = dlsym(library, "SLSSpaceDestroy")
        else { return nil }
        connection = unsafeBitCast(main, to: MainConnection.self)()
        self.create = unsafeBitCast(create, to: CreateSpace.self)
        setLevel = unsafeBitCast(level, to: SetLevel.self)
        self.show = unsafeBitCast(show, to: SpacesCall.self)
        self.hide = unsafeBitCast(hide, to: SpacesCall.self)
        addWindows = unsafeBitCast(add, to: AddWindows.self)
        destroySpace = unsafeBitCast(destroy, to: DestroySpace.self)
    }

    /// Moves `window` (which must already be on screen, so it has a number) into the space above the lock screen and shows that space.
    func place(_ window: NSWindow) -> Bool {
        guard window.windowNumber > 0 else { return false }
        let id: Int32
        if let space {
            id = space
        } else {
            id = create(connection, 1, 0)
            guard id != 0 else { return false }
            _ = setLevel(connection, id, Self.level)
            space = id
        }
        show(connection, [id] as CFArray)
        addWindows(connection, id, [window.windowNumber] as CFArray, 7)
        return true
    }

    /// Stops showing the space (the window should be taken away first).
    func release() {
        guard let space else { return }
        hide(connection, [space] as CFArray)
    }

    /// Island is quitting: the space is destroyed, so nothing stays above the lock screen.
    func destroy() {
        guard let space else { return }
        hide(connection, [space] as CFArray)
        destroySpace(connection, space)
        self.space = nil
    }
}
