import AppKit
import DockyardCore
import SwiftUI

@MainActor @Observable final class CompanionDrawerState {
    var search = ""
    var filter = CompanionProjects.Filter.all
    var expandedProject: Project.ID?
    var collapsedSections = Set<CompanionProjects.Section>()
    var resourcesExpanded = UserDefaults.standard.object(forKey: "companionResourcesExpanded") as? Bool ?? true {
        didSet { UserDefaults.standard.set(resourcesExpanded, forKey: "companionResourcesExpanded") }
    }
    @ObservationIgnored var scrollOffset: CGFloat = 0
}

@MainActor final class CompanionDrawer: NSObject, NSPopoverDelegate, NSWindowDelegate, NSToolbarDelegate {
    static let attachedWidth: CGFloat = 460
    static let attachedHeight: CGFloat = 560
    static let detachedSize = NSSize(width: 740, height: 600)
    static let detachedMinimum = NSSize(width: 500, height: 380)

    private let popover = NSPopover()
    private let frameName = "DockyardCompanionDrawer"
    private let dockItem = NSToolbarItem.Identifier("DockyardDockDrawer")
    private unowned let companion: CompanionController
    private var detachedWindow: NSWindow?
    private weak var attachedWindow: NSWindow?
    private var previousApplication: NSRunningApplication?
    private var restoresFocus = false
    private var closing = false

    init(_ companion: CompanionController) {
        self.companion = companion
        super.init()
        popover.behavior = .transient
        popover.delegate = self
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(applicationActivated), name: NSApplication.didBecomeActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(applicationDeactivated), name: NSApplication.didResignActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(windowFocused(_:)), name: NSWindow.didBecomeKeyNotification, object: nil)
        center.addObserver(self, selector: #selector(windowResignedFocus(_:)), name: NSWindow.didResignKeyNotification, object: nil)
        center.addObserver(self, selector: #selector(applicationHidden), name: NSApplication.didHideNotification, object: nil)
        center.addObserver(self, selector: #selector(applicationShown), name: NSApplication.didUnhideNotification, object: nil)
    }

    func toggle(at anchor: NSView) {
        if let window = detachedWindow {
            if NSApp.isActive, window.isVisible, window.isKeyWindow {
                window.orderOut(nil)
                companion.drawerVisibilityChanged(false)
            } else { reveal(at: anchor) }
        } else if popover.isShown {
            dismissAttached(restoreFocus: true)
        } else {
            reveal(at: anchor)
        }
    }

    func reveal(at anchor: NSView) {
        if let detachedWindow {
            NSApp.activate()
            if detachedWindow.isMiniaturized { detachedWindow.deminiaturize(nil) }
            detachedWindow.makeKeyAndOrderFront(nil)
            companion.drawerVisibilityChanged(detachedWindow.isVisible)
            return
        }
        guard !popover.isShown, !closing, let anchorWindow = anchor.window else { return }
        let foreground = NSWorkspace.shared.frontmostApplication
        previousApplication = foreground?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : foreground
        if !NSApp.isActive { NSApp.activate() }
        let maxHeight = (anchorWindow.screen?.visibleFrame.height ?? Self.attachedHeight + 14) - 14
        let height = min(Self.attachedHeight, max(320, maxHeight))
        popover.contentViewController = NSHostingController(rootView: CompanionPanelRoot(companion: companion, attachedHeight: height))
        popover.contentSize = NSSize(width: Self.attachedWidth, height: height)
        popover.animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
        companion.drawerVisibilityChanged(popover.isShown)
    }

    func dismissAttached(restoreFocus: Bool = false) {
        if !restoreFocus { restoresFocus = false }
        guard popover.isShown, !closing else { return }
        restoresFocus = restoreFocus
        if restoreFocus { popover.performClose(nil) }
        else { popover.close() }
    }

    func dismissCurrent() {
        if let detachedWindow {
            detachedWindow.orderOut(nil)
            companion.drawerVisibilityChanged(false)
        } else { dismissAttached(restoreFocus: true) }
    }

    func detach() {
        guard detachedWindow == nil else { return }
        let host = NSHostingView(rootView: CompanionPanelRoot(companion: companion))
        host.sizingOptions = []
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: Self.detachedSize),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        let content = NSView(frame: NSRect(origin: .zero, size: Self.detachedSize))
        host.frame = content.bounds
        host.autoresizingMask = [.width, .height]
        content.addSubview(host)
        window.contentView = content
        window.title = "Dockyard Companion"
        window.identifier = NSUserInterfaceItemIdentifier("DockyardCompanion")
        window.setAccessibilityIdentifier("dockyardCompanionWindow")
        window.isReleasedWhenClosed = false
        let toolbar = NSToolbar(identifier: "DockyardCompanionToolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        window.toolbar = toolbar
        window.contentMinSize = Self.detachedMinimum
        window.setContentSize(Self.detachedSize)
        window.center()
        if window.setFrameUsingName(frameName) { constrainToScreen(window) }
        window.delegate = self
        detachedWindow = window
        companion.drawerDetachedChanged(true)
        dismissAttached()
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        window.contentMinSize = Self.detachedMinimum
        companion.drawerVisibilityChanged(window.isVisible)
    }

    func closeDetached() { detachedWindow?.close() }

    @objc private func applicationActivated() {
        guard popover.isShown, !closing, let window = popover.contentViewController?.view.window else { return }
        attachedWindow = window
        if !window.isKeyWindow { window.makeKey() }
    }

    @objc private func applicationDeactivated() { dismissAttached() }

    @objc private func windowFocused(_ notification: Notification) {
        guard let window = notification.object as? NSWindow,
              window === detachedWindow || window === popover.contentViewController?.view.window else { return }
        companion.drawerDidFocus()
    }

    @objc private func windowResignedFocus(_ notification: Notification) {
        guard let window = notification.object as? NSWindow,
              window === detachedWindow || window === popover.contentViewController?.view.window else { return }
        companion.drawerDidResignFocus()
    }

    @objc private func applicationHidden() {
        if detachedWindow != nil { companion.drawerVisibilityChanged(false) }
    }

    @objc private func applicationShown() {
        if let detachedWindow, detachedWindow.isVisible, !detachedWindow.isMiniaturized {
            companion.drawerVisibilityChanged(true)
        }
    }

    func popoverDidShow(_ notification: Notification) {
        if NSApp.isActive { applicationActivated() }
    }

    func popoverWillClose(_ notification: Notification) { closing = true }

    func popoverDidClose(_ notification: Notification) {
        closing = false
        let previous = restoresFocus ? previousApplication : nil
        restoresFocus = false
        previousApplication = nil
        let presented = attachedWindow ?? popover.contentViewController?.view.window
        attachedWindow = nil
        popover.contentViewController = nil
        if detachedWindow?.isVisible != true { companion.drawerVisibilityChanged(false) }

        if NSApp.isActive, let previous, !previous.isTerminated,
           !NSApp.windows.contains(where: { $0 !== presented && $0.isVisible && $0.canBecomeKey }) {
            NSApp.yieldActivation(to: previous)
            previous.activate()
        }
    }

    func windowDidMove(_ notification: Notification) { saveFrame() }
    func windowDidResize(_ notification: Notification) { saveFrame() }
    func windowDidMiniaturize(_ notification: Notification) { companion.drawerVisibilityChanged(false) }
    func windowDidDeminiaturize(_ notification: Notification) { companion.drawerVisibilityChanged(true) }

    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        let minimum = sender.frameRect(forContentRect: NSRect(origin: .zero, size: Self.detachedMinimum)).size
        return NSSize(width: max(frameSize.width, minimum.width), height: max(frameSize.height, minimum.height))
    }

    func windowWillClose(_ notification: Notification) {
        guard let detachedWindow, notification.object as? NSWindow === detachedWindow else { return }
        saveFrame()
        self.detachedWindow = nil
        companion.drawerVisibilityChanged(false)
        companion.drawerDetachedChanged(false)
    }

    private func saveFrame() {
        if let window = detachedWindow, !window.isMiniaturized, !window.styleMask.contains(.fullScreen) {
            window.saveFrame(usingName: frameName)
        }
    }

    private func constrainToScreen(_ window: NSWindow) {
        let frame = window.frame
        let best = NSScreen.screens.map(\.visibleFrame).max {
            let first = $0.intersection(frame), second = $1.intersection(frame)
            return first.width * first.height < second.width * second.height
        }
        guard let visible = best, let target = visible.intersects(frame) ? visible : NSScreen.main?.visibleFrame else { return }
        let width = min(target.width, max(window.minSize.width, frame.width))
        let height = min(target.height, max(window.minSize.height, frame.height))
        let x = min(max(frame.minX, target.minX), target.maxX - width)
        let y = min(max(frame.minY, target.minY), target.maxY - height)
        window.setFrame(NSRect(x: x, y: y, width: width, height: height), display: false)
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { [.flexibleSpace, dockItem] }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { [.flexibleSpace, dockItem] }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        guard identifier == dockItem else { return nil }
        let item = NSToolbarItem(itemIdentifier: identifier)
        item.label = "Reattach to Menu Bar"
        item.paletteLabel = item.label
        item.toolTip = item.label
        item.image = NSImage(systemSymbolName: "macwindow.and.cursorarrow", accessibilityDescription: item.label)
        item.target = self
        item.action = #selector(reattach)
        return item
    }

    @objc private func reattach() { companion.reattachPanel() }
}
