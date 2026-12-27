import AppKit
import SwiftUI
import WindowDimmerCore

@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem?
    private var popover: NSPopover?
    private var fallbackPanel: NSPanel?
    private var controller: DimmerController?
    private var globalMouseMonitor: Any?

    public override init() {
        super.init()
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        let windowListService = CGWindowListService()
        let permissionChecker = AccessibilityPermissionChecker()
        let windowTracker = AccessibilityWindowTracker(windowListProvider: windowListService)
        let overlayFactory = AppKitOverlayWindowFactory()
        let hotKeyService = CarbonHotKeyService()

        let dimmerController = DimmerController(
            permissionChecker: permissionChecker,
            windowTracker: windowTracker,
            windowListProvider: windowListService,
            overlayFactory: overlayFactory,
            hotKeyService: hotKeyService
        )
        dimmerController.onPermissionRequired = { [weak self] in
            self?.showControlUI()
        }
        self.controller = dimmerController

        setupStatusItemAndPopover(controller: dimmerController)
        dimmerController.start()
        installGlobalMouseBoostMonitor()

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            self?.showControlUI()
        }
    }

    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showControlUI()
        return true
    }

    public func applicationWillTerminate(_ notification: Notification) {
        if let monitor = globalMouseMonitor {
            NSEvent.removeMonitor(monitor)
            globalMouseMonitor = nil
        }
        controller?.stop()
    }

    private func installGlobalMouseBoostMonitor() {
        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]
        ) { [weak self] event in
            let isDrag = event.type == .leftMouseDragged
            MainActor.assumeIsolated {
                guard let controller = self?.controller, controller.dimmedWindowCount > 0 else {
                    return
                }
                if isDrag {
                    controller.syncActiveWindowDragImmediately(boostDuration: 0.45)
                } else {
                    controller.syncOverlaysImmediately(boostDuration: 0.5)
                }
            }
        }
    }

    private func setupStatusItemAndPopover(controller: DimmerController) {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            let icon = NSImage(systemSymbolName: "sun.min.fill", accessibilityDescription: "Window Dimmer")
                ?? NSImage(systemSymbolName: "sun.min", accessibilityDescription: "Window Dimmer")
                ?? NSImage(systemSymbolName: "circle.lefthalf.filled", accessibilityDescription: "Window Dimmer")
            icon?.isTemplate = true
            button.image = icon
            button.toolTip = "Window Dimmer"
            button.target = self
            button.action = #selector(togglePopover(_:))
        }
        self.statusItem = item

        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = true
        popover.contentViewController = NSHostingController(
            rootView: MenuBarPopoverView(controller: controller)
        )
        self.popover = popover
    }

    private func isStatusButtonVisiblyAccessible(_ button: NSStatusBarButton) -> Bool {
        guard let buttonWindow = button.window,
              buttonWindow.isVisible,
              buttonWindow.frame.width > 0 else {
            return false
        }
        if let screen = buttonWindow.screen ?? NSScreen.main {
            if let rightArea = screen.auxiliaryTopRightArea, rightArea.width > 0 {
                // On notched MacBooks, status items pushed left of auxiliaryTopRightArea are hidden under the notch
                if buttonWindow.frame.minX < rightArea.minX - 2 {
                    return false
                }
            }
        }
        return true
    }

    private func showControlUI() {
        controller?.refreshAccessibilityTrust()
        NSApp.activate(ignoringOtherApps: true)

        if let popover,
           let button = statusItem?.button,
           isStatusButtonVisiblyAccessible(button) {
            fallbackPanel?.orderOut(nil)
            if !popover.isShown {
                popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            }
            return
        }

        // Fallback floating panel when the menu bar icon is occluded (e.g., behind the MacBook Pro notch)
        guard let controller else { return }
        if fallbackPanel == nil {
            let hosting = NSHostingController(rootView: MenuBarPopoverView(controller: controller))
            let panel = NSPanel(contentViewController: hosting)
            panel.title = "Window Dimmer"
            panel.styleMask = [.titled, .closable, .utilityWindow, .nonactivatingPanel]
            panel.isFloatingPanel = true
            panel.level = .floating
            panel.hidesOnDeactivate = false
            panel.isReleasedWhenClosed = false
            panel.center()
            fallbackPanel = panel
        }
        fallbackPanel?.makeKeyAndOrderFront(nil)
    }

    @objc private func togglePopover(_ sender: AnyObject?) {
        guard let popover else {
            showControlUI()
            return
        }

        if popover.isShown {
            popover.performClose(sender)
        } else {
            showControlUI()
        }
    }
}
