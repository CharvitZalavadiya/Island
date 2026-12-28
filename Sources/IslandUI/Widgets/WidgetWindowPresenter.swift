import AppKit
import SwiftUI
import IslandCore

/// The window the board is in: transparent, never takes the keyboard, and does not appear in the app switcher.
final class WidgetPanel: NSPanel {
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isMovable = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// The view that holds the cards. It measures itself from them (`fittingSize`) and says when that changes (a card comes or goes, the
/// lyrics open), so the window around it can follow.
final class WidgetHostingView: NSHostingView<WidgetBoardView> {
    var onContentSizeChange: (() -> Void)?

    override func invalidateIntrinsicContentSize() {
        super.invalidateIntrinsicContentSize()
        onContentSizeChange?()
    }

    /// The cards can reach their new size a moment after the invalidation above (SwiftUI settles on its own schedule, and a long
    /// list of tasks takes longer), and the window may have followed them on its own, from its top edge. So the window is also told
    /// whenever the view has laid itself out; it only moves if it is not where it belongs, which ends the exchange.
    override func layout() {
        super.layout()
        onContentSizeChange?()
    }
}

/// Shows the board in a `WidgetPanel`, over the lock screen (through `LockScreenSpace`) or as an ordinary window on the desktop.
@MainActor
final class WidgetWindowPresenter: WidgetPresenting {
    private var panel: WidgetPanel?
    private weak var board: WidgetBoardController?
    private var host: WidgetHostingView?
    private var position = WidgetPosition.bottomCenter
    private var space: LockScreenSpace?
    private var onLockScreen = false

    var isShowing: Bool { panel?.isVisible == true }

    func attach(_ board: WidgetBoardController) { self.board = board }

    func show(onLockScreen: Bool, position: WidgetPosition) -> Bool {
        guard let board else { return false }
        self.position = position
        self.onLockScreen = onLockScreen
        var lockSpace: LockScreenSpace?
        if onLockScreen {
            if space == nil { space = LockScreenSpace() }
            guard let made = space else { return false }       // this macOS does not offer what drawing over the lock screen needs
            lockSpace = made
        }
        let panel = WidgetPanel()
        panel.level = onLockScreen ? .screenSaver : .floating
        let host = WidgetHostingView(rootView: WidgetBoardView(board: board))
        host.onContentSizeChange = { [weak self] in
            // After the update that changed it is done.
            DispatchQueue.main.async { self?.layout() }
        }
        panel.contentView = host
        self.panel = panel
        self.host = host
        layout()
        panel.orderFrontRegardless()
        if let lockSpace, !lockSpace.place(panel) {
            host.onContentSizeChange = nil
            panel.orderOut(nil)
            panel.contentView = nil
            self.panel = nil
            self.host = nil
            return false
        }
        return true
    }

    func move(to position: WidgetPosition) {
        self.position = position
        layout()
    }

    func hide() {
        guard let panel else { return }
        host?.onContentSizeChange = nil
        panel.orderOut(nil)
        panel.contentView = nil
        panel.close()
        self.panel = nil
        host = nil
        if onLockScreen { space?.release() }
    }

    /// Island is quitting.
    func shutdown() {
        hide()
        space?.destroy()
        space = nil
    }

    /// The board sits in the place of the three by three grid the person chose, on the main screen.
    private func layout() {
        guard let panel, let host, let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let size = host.fittingSize
        guard size.width > 0, size.height > 0 else { return }
        let frame = screen.frame
        let side: CGFloat = 28
        let top: CGFloat = 64            // clear of the menu bar and the notch
        let bottom: CGFloat = 56         // clear of the Dock's reach
        let x: CGFloat = switch position.column {
        case 0: frame.minX + side
        case 1: frame.midX - size.width / 2
        default: frame.maxX - size.width - side
        }
        let y: CGFloat = switch position.row {
        case 0: frame.maxY - top - size.height
        case 1: frame.midY - size.height / 2
        default: frame.minY + bottom
        }
        let target = CGRect(x: x, y: y, width: size.width, height: size.height)
        if panel.frame != target { panel.setFrame(target, display: true) }
    }
}
