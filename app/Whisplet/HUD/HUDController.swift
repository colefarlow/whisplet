import AppKit
import SwiftUI

/// The floating pill. It is a non-activating panel: it shows what Whisplet is
/// doing without ever taking keyboard focus from the editor the user is typing in.
@MainActor
final class HUDController {
    private var panel: NSPanel?
    private var hosting: NSHostingView<HUDView>?
    private let coordinator: SessionCoordinator
    /// Called when the user clicks the HUD's recovery button. The app opens the
    /// main window; the HUD itself never becomes key.
    var onShowRecovery: (() -> Void)?
    var onCopyText: ((String) -> Void)?
    var onDismiss: (() -> Void)?
    var onHoverChanged: ((Bool) -> Void)?

    init(coordinator: SessionCoordinator) {
        self.coordinator = coordinator
    }

    func show() {
        if panel == nil { build() }
        guard let panel, let hosting else { return }
        // The recovery state adds a button and a longer readout, so the panel
        // has to be measured every time rather than once at construction.
        hosting.layoutSubtreeIfNeeded()
        panel.setContentSize(hosting.fittingSize)
        position(panel)
        // orderFrontRegardless, never makeKey: showing the HUD must not steal
        // focus from whatever the user is typing in.
        panel.orderFrontRegardless()
    }

    func hide() {
        panel?.orderOut(nil)
        onHoverChanged?(false)
    }

    private func build() {
        let hosting = NSHostingView(rootView: HUDView(
            coordinator: coordinator,
            onShowRecovery: { [weak self] in self?.onShowRecovery?() },
            onCopyText: { [weak self] text in self?.onCopyText?(text) },
            onClose: { [weak self] in self?.onDismiss?(); self?.hide() },
            onHoverChanged: { [weak self] hovered in self?.onHoverChanged?(hovered) },
            onSizeChanged: { [weak self] size in self?.resize(to: size) }))
        hosting.translatesAutoresizingMaskIntoConstraints = false
        self.hosting = hosting

        let panel = NonActivatingPanel(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 64),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false)
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = false
        panel.acceptsMouseMovedEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.contentView = hosting
        panel.setContentSize(hosting.fittingSize)
        self.panel = panel
    }

    private func position(_ panel: NSPanel) {
        guard let screen = NSScreen.main else { return }
        let size = panel.frame.size
        let frame = screen.visibleFrame
        panel.setFrameOrigin(NSPoint(x: frame.midX - size.width / 2, y: frame.minY + 12))
    }

    private func resize(to size: CGSize) {
        guard let panel, size.width > 0, size.height > 0 else { return }
        let current = panel.contentView?.frame.size ?? .zero
        guard abs(current.width - size.width) > 0.5 || abs(current.height - size.height) > 0.5 else { return }
        panel.setContentSize(size)
        position(panel)
    }
}

/// A panel that refuses to become key. Without this the HUD would pull focus
/// out of the editor the moment it appeared.
private final class NonActivatingPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}
