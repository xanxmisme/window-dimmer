import CoreGraphics
import Foundation
import Testing
@testable import WindowDimmerCore

@MainActor
private final class MockPermissionChecker: PermissionChecking {
    var trusted: Bool
    var promptCalls: [Bool] = []
    var openSettingsCallCount = 0

    init(trusted: Bool = true) {
        self.trusted = trusted
    }

    func isAccessibilityTrusted(prompt: Bool) -> Bool {
        promptCalls.append(prompt)
        return trusted
    }

    func openAccessibilitySettings() {
        openSettingsCallCount += 1
    }
}

@MainActor
private final class MockOverlayWindow: OverlayWindowControlling {
    var isVisible: Bool = false
    var currentFrame: CGRect = .zero
    var currentOpacity: Double = 0.0
    var currentWarmth: Double = 0.0
    var currentOcclusionRects: [CGRect] = []
    var ignoresMouseEvents: Bool = true

    var updateCount = 0
    var hideCount = 0
    var closeCount = 0

    func update(
        cocoaFrame: CGRect,
        appearance: DimmingAppearance,
        occlusionLocalRects: [CGRect]
    ) {
        updateCount += 1
        isVisible = true
        currentFrame = cocoaFrame
        currentOpacity = appearance.opacity
        currentWarmth = appearance.warmth
        currentOcclusionRects = occlusionLocalRects
    }

    func hide() {
        hideCount += 1
        isVisible = false
    }

    func close() {
        closeCount += 1
        isVisible = false
    }
}

@MainActor
private final class MockOverlayFactory: OverlayWindowFactory {
    var createdOverlays: [MockOverlayWindow] = []

    func makeOverlayWindow() -> any OverlayWindowControlling {
        let overlay = MockOverlayWindow()
        createdOverlays.append(overlay)
        return overlay
    }
}

@MainActor
private final class MockWindowTracker: AccessibilityWindowTracking {
    var onEvent: (@MainActor (WindowEvent) -> Void)?
    var startTrackingCallCount = 0
    var stopTrackingCallCount = 0
    var focusedWindow: WindowSnapshot?
    var refreshedWindows: [WindowIdentifier: WindowSnapshot] = [:]

    func startTracking() {
        startTrackingCallCount += 1
    }

    func stopTracking() {
        stopTrackingCallCount += 1
    }

    func currentFocusedExternalWindow() -> WindowSnapshot? {
        focusedWindow
    }

    func refreshWindow(_ id: WindowIdentifier) -> WindowSnapshot? {
        refreshedWindows[id]
    }

    func emit(_ event: WindowEvent) {
        onEvent?(event)
    }
}

@MainActor
private final class MockWindowListProvider: WindowListProviding {
    var selfPID: pid_t = 9999
    var primaryScreenHeight: CGFloat = 1000.0
    var onScreenWindows: [OnScreenWindowInfo] = []

    func onScreenLayerZeroWindows() -> [OnScreenWindowInfo] {
        onScreenWindows
    }
}

@MainActor
private final class MockHotKeyService: HotKeyRegistering {
    var onHotKey: (@MainActor (HotKeyAction) -> Void)?
    var shouldSucceed: Bool = true
    var registerCallCount = 0
    var unregisterCallCount = 0

    @discardableResult
    func registerDefaults() -> Bool {
        registerCallCount += 1
        return shouldSucceed
    }

    func unregisterAll() {
        unregisterCallCount += 1
    }

    func trigger(_ action: HotKeyAction) {
        onHotKey?(action)
    }
}

@Suite("DimmerController Integration & State Machine Tests")
@MainActor
struct DimmerControllerTests {
    private struct Harness {
        let controller: DimmerController
        let permissions: MockPermissionChecker
        let tracker: MockWindowTracker
        let windowList: MockWindowListProvider
        let overlays: MockOverlayFactory
        let hotKeys: MockHotKeyService
    }

    private func makeHarness(trusted: Bool = true) -> Harness {
        let permissions = MockPermissionChecker(trusted: trusted)
        let tracker = MockWindowTracker()
        let windowList = MockWindowListProvider()
        let overlays = MockOverlayFactory()
        let hotKeys = MockHotKeyService()
        let controller = DimmerController(
            permissionChecker: permissions,
            windowTracker: tracker,
            windowListProvider: windowList,
            overlayFactory: overlays,
            hotKeyService: hotKeys,
            trustPollInterval: 0,
            reconcileInterval: 0
        )
        return Harness(
            controller: controller,
            permissions: permissions,
            tracker: tracker,
            windowList: windowList,
            overlays: overlays,
            hotKeys: hotKeys
        )
    }

    private func makeSnapshot(
        pid: pid_t = 100,
        hash: UInt = 1001,
        windowNumber: CGWindowID? = 50,
        frame: CGRect = CGRect(x: 100, y: 100, width: 600, height: 400),
        isMinimized: Bool = false,
        isHidden: Bool = false,
        isFocused: Bool = true
    ) -> WindowSnapshot {
        WindowSnapshot(
            id: WindowIdentifier(pid: pid, axElementHash: hash),
            pid: pid,
            windowNumber: windowNumber,
            quartzFrame: frame,
            isMinimized: isMinimized,
            isHidden: isHidden,
            isFocused: isFocused
        )
    }

    @Test("Hotkeys step opacity, clamp at bounds, sync slider, toggle, warmth, and clear")
    func hotkeySteppingSliderToggleWarmthAndClear() {
        let h = makeHarness(trusted: true)
        let win = makeSnapshot()
        h.tracker.focusedWindow = win
        h.windowList.onScreenWindows = [
            OnScreenWindowInfo(windowNumber: 50, ownerPID: 100, layer: 0, alpha: 1.0, quartzBounds: win.quartzFrame),
        ]

        h.controller.start()
        defer { h.controller.stop() }

        #expect(h.controller.hotKeysRegistered == true)
        #expect(h.controller.activeTargetWindow == win)
        #expect(h.controller.activeDimmingOpacity == 0.0)

        // Step down brightness (⌃⌘-) increases opacity up to 0.90
        for stepIndex in 1...11 {
            h.hotKeys.trigger(.dimMore)
            let expected = min(0.9, Double(stepIndex) * 0.1)
            #expect(abs(h.controller.activeDimmingOpacity - expected) < 1e-9)
        }
        #expect(h.overlays.createdOverlays.count == 1)
        let overlay = h.overlays.createdOverlays[0]
        #expect(overlay.isVisible == true)
        #expect(overlay.currentOpacity == 0.9)

        // Step up brightness (⌃⌘+) decreases opacity down to 0.0
        for stepIndex in (0...8).reversed() {
            h.hotKeys.trigger(.dimLess)
            let expected = Double(stepIndex) * 0.1
            #expect(abs(h.controller.activeDimmingOpacity - expected) < 1e-9)
        }
        #expect(overlay.isVisible == false)

        // Clamping extra ⌃⌘+ stays at 0.0
        h.hotKeys.trigger(.dimLess)
        #expect(h.controller.activeDimmingOpacity == 0.0)

        // Slider sets opacity and warmth updates live overlay
        h.controller.setActiveWindowOpacity(0.55)
        h.controller.setWarmth(0.75)
        #expect(h.controller.activeDimmingOpacity == 0.55)
        #expect(overlay.isVisible == true)
        #expect(overlay.currentOpacity == 0.55)
        #expect(overlay.currentWarmth == 0.75)

        // Toggle dim off saves 0.55, then toggle dim on restores 0.55
        h.hotKeys.trigger(.toggleDim)
        #expect(h.controller.activeDimmingOpacity == 0.0)
        #expect(overlay.isVisible == false)

        h.hotKeys.trigger(.toggleDim)
        #expect(h.controller.activeDimmingOpacity == 0.55)
        #expect(overlay.isVisible == true)

        // clearActiveWindow resets opacity AND lastNonZeroOpacity
        h.controller.clearActiveWindow()
        #expect(h.controller.activeDimmingOpacity == 0.0)
        #expect(overlay.closeCount == 1)
        #expect(h.controller.trackedWindows[win.id]?.lastNonZeroOpacity == nil)

        // Subsequent toggle restores default step (0.1), not stale 0.55
        h.hotKeys.trigger(.toggleDim)
        #expect(h.controller.activeDimmingOpacity == 0.1)

        // clearAllWindows closes all overlays and resets all states
        h.controller.clearAllWindows()
        #expect(h.controller.activeDimmingOpacity == 0.0)
        #expect(h.controller.dimmedWindowCount == 0)
        #expect(h.overlays.createdOverlays.allSatisfy { !$0.isVisible })
    }

    @Test("Window move, resize, minimize, deminiaturize, close, and reconcile cleanup")
    func windowLifecycleEventsAndReconciliation() {
        let h = makeHarness(trusted: true)
        let win = makeSnapshot(frame: CGRect(x: 100, y: 100, width: 500, height: 300))
        h.tracker.focusedWindow = win
        h.windowList.onScreenWindows = [
            OnScreenWindowInfo(windowNumber: 50, ownerPID: 100, layer: 0, alpha: 1.0, quartzBounds: win.quartzFrame),
        ]

        h.controller.start()
        defer { h.controller.stop() }

        h.controller.setActiveWindowOpacity(0.4)
        let overlay = h.overlays.createdOverlays[0]
        #expect(overlay.currentFrame == CGRect(x: 100, y: 600, width: 500, height: 300))

        // Move & resize
        let movedFrame = CGRect(x: 250, y: 200, width: 700, height: 400)
        let movedWin = makeSnapshot(frame: movedFrame)
        h.windowList.onScreenWindows = [
            OnScreenWindowInfo(windowNumber: 50, ownerPID: 100, layer: 0, alpha: 1.0, quartzBounds: movedFrame),
        ]
        h.tracker.emit(.windowMovedOrResized(movedWin))
        #expect(overlay.currentFrame == CGRect(x: 250, y: 400, width: 700, height: 400))

        // Minimize hides overlay
        h.tracker.emit(.windowMinimized(win.id))
        #expect(overlay.isVisible == false)
        #expect(h.controller.trackedWindows[win.id]?.snapshot.isMinimized == true)

        // Deminiaturize restores overlay
        h.tracker.emit(.windowDeminiaturized(movedWin))
        #expect(overlay.isVisible == true)
        #expect(overlay.currentFrame == CGRect(x: 250, y: 400, width: 700, height: 400))

        // Close removes overlay and resets active target/slider
        h.tracker.emit(.windowClosed(win.id))
        #expect(overlay.closeCount == 1)
        #expect(h.controller.trackedWindows[win.id] == nil)
        #expect(h.controller.activeTargetWindow == nil)
        #expect(h.controller.activeDimmingOpacity == 0.0)

        // Reconcile cleanup when window disappears from CGWindowList and refreshWindow returns nil
        let ghostWin = makeSnapshot(pid: 200, hash: 2002, windowNumber: 60, frame: CGRect(x: 50, y: 50, width: 300, height: 200))
        h.windowList.onScreenWindows = [
            OnScreenWindowInfo(windowNumber: 60, ownerPID: 200, layer: 0, alpha: 1.0, quartzBounds: ghostWin.quartzFrame),
        ]
        h.tracker.emit(.focusedWindowChanged(ghostWin))
        h.controller.setActiveWindowOpacity(0.5)
        let ghostOverlay = h.overlays.createdOverlays[1]
        #expect(ghostOverlay.isVisible == true)

        // Remove from onScreenWindows and refreshWindow returns nil -> closed via reconcileAllOverlays
        h.windowList.onScreenWindows = []
        h.tracker.refreshedWindows[ghostWin.id] = nil
        h.controller.reconcileAllOverlays()

        #expect(ghostOverlay.closeCount == 1)
        #expect(h.controller.trackedWindows[ghostWin.id] == nil)
        #expect(h.controller.activeTargetWindow == nil)
        #expect(h.controller.activeDimmingOpacity == 0.0)
    }

    @Test("Retains activeTargetWindow across focus nil and preserves identity when windowNumber toggles")
    func retainsActiveTargetAndStableIdentifier() {
        let h = makeHarness(trusted: true)
        let id = WindowIdentifier(pid: 100, axElementHash: 777)
        let winWithoutNumber = WindowSnapshot(
            id: id,
            pid: 100,
            windowNumber: nil,
            quartzFrame: CGRect(x: 100, y: 100, width: 400, height: 300),
            isFocused: true
        )
        let winWithNumber = WindowSnapshot(
            id: id,
            pid: 100,
            windowNumber: 88,
            quartzFrame: CGRect(x: 100, y: 100, width: 400, height: 300),
            isFocused: true
        )

        h.tracker.focusedWindow = winWithoutNumber
        h.windowList.onScreenWindows = [
            OnScreenWindowInfo(windowNumber: 88, ownerPID: 100, layer: 0, alpha: 1.0, quartzBounds: winWithNumber.quartzFrame),
        ]

        h.controller.start()
        defer { h.controller.stop() }

        h.controller.setActiveWindowOpacity(0.3)
        #expect(h.controller.activeDimmingOpacity == 0.3)

        // Clicking menu bar icon causes focusedWindowChanged(nil): active target must be retained
        h.tracker.emit(.focusedWindowChanged(nil))
        #expect(h.controller.activeTargetWindow?.id == id)
        #expect(h.controller.activeDimmingOpacity == 0.3)

        // Slider adjustment while focus is nil still controls the retained active window
        h.controller.setActiveWindowOpacity(0.6)
        #expect(h.controller.activeDimmingOpacity == 0.6)
        #expect(h.overlays.createdOverlays[0].currentOpacity == 0.6)

        // Refocusing same window with windowNumber matched retains same tracked entry & opacity
        h.tracker.emit(.focusedWindowChanged(winWithNumber))
        #expect(h.controller.trackedWindows.count == 1)
        #expect(h.controller.activeDimmingOpacity == 0.6)
        #expect(h.overlays.createdOverlays.count == 1)
    }

    @Test("Independent multi-window dimming levels and z-order occlusion masking")
    func multiWindowDimmingAndOcclusionPropagation() {
        let h = makeHarness(trusted: true)
        let winA = makeSnapshot(pid: 101, hash: 1, windowNumber: 10, frame: CGRect(x: 100, y: 100, width: 500, height: 400))
        let winB = makeSnapshot(pid: 102, hash: 2, windowNumber: 20, frame: CGRect(x: 300, y: 200, width: 400, height: 300))

        h.windowList.onScreenWindows = [
            OnScreenWindowInfo(windowNumber: 10, ownerPID: 101, layer: 0, alpha: 1.0, quartzBounds: winA.quartzFrame),
            OnScreenWindowInfo(windowNumber: 20, ownerPID: 102, layer: 0, alpha: 1.0, quartzBounds: winB.quartzFrame),
        ]

        h.controller.start()
        defer { h.controller.stop() }

        // Focus winA, dim to 0.3
        h.tracker.emit(.focusedWindowChanged(winA))
        h.controller.setActiveWindowOpacity(0.3)
        #expect(h.controller.activeDimmingOpacity == 0.3)

        // Focus winB, dim to 0.7; winB is now in front of winA, plus an invisible helper and tiny helper in front
        h.windowList.onScreenWindows = [
            // Invisible helper window -> ignored
            OnScreenWindowInfo(windowNumber: 901, ownerPID: 500, layer: 0, alpha: 0.01, quartzBounds: winA.quartzFrame),
            // Tiny helper window (< 2pt) -> ignored
            OnScreenWindowInfo(windowNumber: 902, ownerPID: 501, layer: 0, alpha: 1.0, quartzBounds: CGRect(x: 120, y: 120, width: 1.0, height: 100)),
            // Self-PID overlay -> ignored
            OnScreenWindowInfo(windowNumber: 903, ownerPID: h.windowList.selfPID, layer: 0, alpha: 0.7, quartzBounds: winB.quartzFrame),
            // winB in front
            OnScreenWindowInfo(windowNumber: 20, ownerPID: 102, layer: 0, alpha: 1.0, quartzBounds: winB.quartzFrame),
            // winA behind
            OnScreenWindowInfo(windowNumber: 10, ownerPID: 101, layer: 0, alpha: 1.0, quartzBounds: winA.quartzFrame),
        ]

        h.tracker.emit(.focusedWindowChanged(winB))
        #expect(h.controller.activeDimmingOpacity == 0.0)
        h.controller.setActiveWindowOpacity(0.7)

        #expect(h.controller.dimmedWindowCount == 2)
        #expect(h.overlays.createdOverlays.count == 2)

        let overlayA = h.overlays.createdOverlays[0]
        let overlayB = h.overlays.createdOverlays[1]

        #expect(overlayA.currentOpacity == 0.3)
        #expect(overlayB.currentOpacity == 0.7)
        #expect(overlayB.currentOcclusionRects.isEmpty)

        // winA (x:[100,600], y:[100,500]) overlapped by winB (x:[300,700], y:[200,500])
        // Intersection in Quartz: x:[300,600], y:[200,500] -> width 300, height 300
        // Local Cocoa on winA: x = 300 - 100 = 200, y = 500 - 500 = 0
        #expect(overlayA.currentOcclusionRects == [CGRect(x: 200, y: 0, width: 300, height: 300)])

        // Switching focus back to winA restores slider to 0.3 without altering winB's 0.7
        h.tracker.emit(.focusedWindowChanged(winA))
        #expect(h.controller.activeDimmingOpacity == 0.3)
        #expect(h.controller.trackedWindows[winB.id]?.opacity == 0.7)
    }

    @Test("Accessibility untrusted start, grant transition, live revocation, and re-grant recovery")
    func accessibilityTrustLifecycle() {
        let h = makeHarness(trusted: false)
        let win = makeSnapshot()
        h.tracker.focusedWindow = win
        h.windowList.onScreenWindows = [
            OnScreenWindowInfo(windowNumber: 50, ownerPID: 100, layer: 0, alpha: 1.0, quartzBounds: win.quartzFrame),
        ]

        h.controller.start()
        defer { h.controller.stop() }

        #expect(h.controller.isAccessibilityTrusted == false)
        #expect(h.tracker.startTrackingCallCount == 0)
        #expect(h.controller.hotKeysRegistered == true)

        // Operations while untrusted are safe no-ops
        h.hotKeys.trigger(.dimMore)
        h.controller.setActiveWindowOpacity(0.5)
        #expect(h.controller.activeDimmingOpacity == 0.0)
        #expect(h.overlays.createdOverlays.isEmpty)

        // Request permission while still denied opens settings
        h.controller.requestAccessibilityPermission()
        #expect(h.permissions.openSettingsCallCount == 1)

        // Grant permission and refreshAccessibilityTrust -> starts tracking & focuses window
        h.permissions.trusted = true
        h.controller.refreshAccessibilityTrust()
        #expect(h.controller.isAccessibilityTrusted == true)
        #expect(h.tracker.startTrackingCallCount == 1)
        #expect(h.controller.activeTargetWindow == win)

        // Dim window while trusted
        h.controller.setActiveWindowOpacity(0.4)
        let overlay = h.overlays.createdOverlays[0]
        #expect(overlay.isVisible == true)

        // Revoke trust live -> detected on refresh/reconcile, stops tracking, hides overlay, resets active target
        h.permissions.trusted = false
        h.controller.reconcileAllOverlays()
        #expect(h.controller.isAccessibilityTrusted == false)
        #expect(h.tracker.stopTrackingCallCount == 1)
        #expect(overlay.isVisible == false)
        #expect(h.controller.activeTargetWindow == nil)
        #expect(h.controller.activeDimmingOpacity == 0.0)

        // Re-grant trust -> recovers tracking and restores visible overlay
        h.permissions.trusted = true
        h.controller.refreshAccessibilityTrust()
        #expect(h.controller.isAccessibilityTrusted == true)
        #expect(h.tracker.startTrackingCallCount == 2)
        #expect(h.controller.activeTargetWindow == win)
        #expect(h.controller.activeDimmingOpacity == 0.4)
        #expect(overlay.isVisible == true)
    }

    @Test("Application hide, show, space change, termination, and stop() teardown")
    func appEventsSpaceChangeAndStop() {
        let h = makeHarness(trusted: true)
        let win = makeSnapshot()
        h.tracker.focusedWindow = win
        h.windowList.onScreenWindows = [
            OnScreenWindowInfo(windowNumber: 50, ownerPID: 100, layer: 0, alpha: 1.0, quartzBounds: win.quartzFrame),
        ]

        h.controller.start()
        h.controller.setActiveWindowOpacity(0.5)
        let overlay = h.overlays.createdOverlays[0]
        #expect(overlay.isVisible == true)

        // App hidden -> hides overlay
        h.tracker.emit(.applicationHidden(100))
        #expect(overlay.isVisible == false)

        // App shown -> restores overlay
        h.tracker.emit(.applicationShown(100))
        #expect(overlay.isVisible == true)

        // Space changed away -> hides overlay; space changed back -> shows overlay
        h.windowList.onScreenWindows = []
        h.tracker.emit(.activeSpaceChanged)
        #expect(overlay.isVisible == false)

        h.windowList.onScreenWindows = [
            OnScreenWindowInfo(windowNumber: 50, ownerPID: 100, layer: 0, alpha: 1.0, quartzBounds: win.quartzFrame),
        ]
        h.tracker.emit(.activeSpaceChanged)
        #expect(overlay.isVisible == true)

        // App terminated -> closes overlay and clears tracked state
        h.tracker.emit(.applicationTerminated(100))
        #expect(overlay.closeCount == 1)
        #expect(h.controller.trackedWindows.isEmpty)
        #expect(h.controller.activeTargetWindow == nil)

        // Stop tears down tracking and hotkeys
        h.controller.stop()
        #expect(h.tracker.stopTrackingCallCount >= 1)
        #expect(h.hotKeys.unregisterCallCount >= 1)
        #expect(h.controller.hotKeysRegistered == false)
    }

    @Test("Cross-Space overlay stays hidden on focus and move events in another Space")
    func crossSpaceOverlayStaysHiddenOnOtherSpaceEvents() {
        let h = makeHarness(trusted: true)
        let winA = makeSnapshot(pid: 101, hash: 1, windowNumber: 10, frame: CGRect(x: 100, y: 100, width: 500, height: 400))
        let winB = makeSnapshot(pid: 102, hash: 2, windowNumber: 20, frame: CGRect(x: 200, y: 150, width: 600, height: 450))

        // Space 1 active with winA
        h.tracker.focusedWindow = winA
        h.windowList.onScreenWindows = [
            OnScreenWindowInfo(windowNumber: 10, ownerPID: 101, layer: 0, alpha: 1.0, quartzBounds: winA.quartzFrame),
        ]

        h.controller.start()
        defer { h.controller.stop() }

        h.controller.setActiveWindowOpacity(0.5)
        let overlayA = h.overlays.createdOverlays[0]
        #expect(overlayA.isVisible == true)

        // Switch to Space 2 (only winB is on-screen)
        h.windowList.onScreenWindows = [
            OnScreenWindowInfo(windowNumber: 20, ownerPID: 102, layer: 0, alpha: 1.0, quartzBounds: winB.quartzFrame),
        ]
        h.tracker.emit(.activeSpaceChanged)
        #expect(overlayA.isVisible == false)

        // Focus and move/resize events on Space 2 must NOT flash overlayA onto Space 2
        h.tracker.emit(.focusedWindowChanged(winB))
        #expect(overlayA.isVisible == false)

        let movedWinB = makeSnapshot(pid: 102, hash: 2, windowNumber: 20, frame: CGRect(x: 240, y: 180, width: 620, height: 460))
        h.windowList.onScreenWindows = [
            OnScreenWindowInfo(windowNumber: 20, ownerPID: 102, layer: 0, alpha: 1.0, quartzBounds: movedWinB.quartzFrame),
        ]
        h.tracker.emit(.windowMovedOrResized(movedWinB))
        #expect(overlayA.isVisible == false)

        // Switch back to Space 1 -> overlayA is visible again
        h.windowList.onScreenWindows = [
            OnScreenWindowInfo(windowNumber: 10, ownerPID: 101, layer: 0, alpha: 1.0, quartzBounds: winA.quartzFrame),
        ]
        h.tracker.emit(.activeSpaceChanged)
        #expect(overlayA.isVisible == true)
    }

    @Test("stop() followed by start() restores visible overlays in sync with activeDimmingOpacity")
    func stopThenStartRestoresVisibleOverlays() {
        let h = makeHarness(trusted: true)
        let winA = makeSnapshot(pid: 101, hash: 1, windowNumber: 10, frame: CGRect(x: 100, y: 100, width: 500, height: 400))
        h.tracker.focusedWindow = winA
        h.windowList.onScreenWindows = [
            OnScreenWindowInfo(windowNumber: 10, ownerPID: 101, layer: 0, alpha: 1.0, quartzBounds: winA.quartzFrame),
        ]

        h.controller.start()
        h.controller.setActiveWindowOpacity(0.5)
        #expect(h.overlays.createdOverlays.count == 1)
        let firstOverlay = h.overlays.createdOverlays[0]
        #expect(firstOverlay.isVisible == true)
        #expect(firstOverlay.currentOpacity == 0.5)

        // stop() closes overlays
        h.controller.stop()
        #expect(firstOverlay.closeCount == 1)
        #expect(firstOverlay.isVisible == false)

        // start() again with reconcileInterval == 0 must immediately restore a visible overlay at 0.5
        h.controller.start()
        defer { h.controller.stop() }

        #expect(h.controller.activeDimmingOpacity == 0.5)
        #expect(h.controller.dimmedWindowCount == 1)
        #expect(h.overlays.createdOverlays.count == 2)
        let restoredOverlay = h.overlays.createdOverlays[1]
        #expect(restoredOverlay.isVisible == true)
        #expect(restoredOverlay.currentOpacity == 0.5)
    }
}
