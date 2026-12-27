import AppKit
import CoreGraphics
import Foundation
import Testing
@testable import WindowDimmerCore

@MainActor
private final class EdgeMockPermissions: PermissionChecking {
    var trusted: Bool = true
    func isAccessibilityTrusted(prompt: Bool) -> Bool { trusted }
    func openAccessibilitySettings() {}
}

@MainActor
private final class EdgeMockOverlay: OverlayWindowControlling {
    var isVisible: Bool = false
    var currentFrame: CGRect = .zero
    var currentOpacity: Double = 0.0
    var currentWarmth: Double = 0.0
    var currentOcclusionRects: [CGRect] = []
    var ignoresMouseEvents: Bool = true
    var closeCount: Int = 0

    func update(cocoaFrame: CGRect, appearance: DimmingAppearance, occlusionLocalRects: [CGRect]) {
        isVisible = true
        currentFrame = cocoaFrame
        currentOpacity = appearance.opacity
        currentWarmth = appearance.warmth
        currentOcclusionRects = occlusionLocalRects
    }

    func hide() { isVisible = false }
    func close() { closeCount += 1; isVisible = false }
}

@MainActor
private final class EdgeMockOverlayFactory: OverlayWindowFactory {
    var created: [EdgeMockOverlay] = []
    func makeOverlayWindow() -> any OverlayWindowControlling {
        let overlay = EdgeMockOverlay()
        created.append(overlay)
        return overlay
    }
}

@MainActor
private final class EdgeMockTracker: AccessibilityWindowTracking {
    var onEvent: (@MainActor (WindowEvent) -> Void)?
    var focusedWindow: WindowSnapshot?
    func startTracking() {}
    func stopTracking() {}
    func currentFocusedExternalWindow() -> WindowSnapshot? { focusedWindow }
    func refreshWindow(_ id: WindowIdentifier) -> WindowSnapshot? { nil }
}

@MainActor
private final class EdgeMockWindowList: WindowListProviding {
    var selfPID: pid_t = 9999
    var primaryScreenHeight: CGFloat = 1000.0
    var windows: [OnScreenWindowInfo] = []
    func onScreenLayerZeroWindows() -> [OnScreenWindowInfo] { windows }
}

@MainActor
private final class EdgeMockHotKeys: HotKeyRegistering {
    var onHotKey: (@MainActor (HotKeyAction) -> Void)?
    func registerDefaults() -> Bool { true }
    func unregisterAll() {}
}

@Suite("Edge-Case & Lifecycle Regression Tests")
@MainActor
struct EdgeCaseRegressionTests {
    @Test("DimmingOverlayWindow accepts negative multi-monitor origins, fractional sizes, and rejects degenerate rects")
    func overlayNegativeFractionalAndDegenerateFrames() {
        _ = NSApplication.shared
        let window = DimmingOverlayWindow()
        defer { window.close() }

        let leftAboveMonitor = CGRect(x: -1440.0, y: -300.0, width: 800.5, height: 600.25)
        window.update(
            cocoaFrame: leftAboveMonitor,
            appearance: DimmingAppearance(opacity: 0.45, warmth: 0.2),
            occlusionLocalRects: []
        )
        #expect(window.isVisible == true)
        #expect(window.currentFrame.origin.x == -1440.0)
        #expect(window.currentFrame.origin.y == -300.0)

        for invalid in [
            CGRect(x: 0, y: 0, width: 0, height: 100),
            CGRect(x: 0, y: 0, width: -10, height: 100),
            CGRect(x: CGFloat.nan, y: 0, width: 100, height: 100),
        ] {
            window.update(cocoaFrame: invalid, appearance: DimmingAppearance(opacity: 0.5), occlusionLocalRects: [])
            #expect(window.isVisible == false)
        }
    }

    @Test("OcclusionCalculator handles large occlusion chain (250 front windows) accurately")
    func largeOcclusionChain() {
        let targetFrame = CGRect(x: 100, y: 100, width: 800, height: 600)
        var windows: [OnScreenWindowInfo] = []
        windows.reserveCapacity(252)
        for index in 1...250 {
            let xOffset = CGFloat(100 + (index % 200))
            let yOffset = CGFloat(100 + (index % 150))
            windows.append(
                OnScreenWindowInfo(
                    windowNumber: CGWindowID(index),
                    ownerPID: pid_t(100 + (index % 5)),
                    layer: 0,
                    alpha: 1.0,
                    quartzBounds: CGRect(x: xOffset, y: yOffset, width: 200, height: 150)
                )
            )
        }
        windows.append(
            OnScreenWindowInfo(
                windowNumber: 9001,
                ownerPID: 42,
                layer: 0,
                alpha: 1.0,
                quartzBounds: targetFrame
            )
        )
        // Behind target -> must be excluded
        windows.append(
            OnScreenWindowInfo(
                windowNumber: 9002,
                ownerPID: 43,
                layer: 0,
                alpha: 1.0,
                quartzBounds: targetFrame
            )
        )

        let rects = OcclusionCalculator.occludingLocalRects(
            targetQuartzFrame: targetFrame,
            targetWindowNumber: 9001,
            targetPID: 42,
            selfPID: 9999,
            onScreenWindows: windows,
            primaryScreenHeight: 1000
        )
        #expect(rects.count == 250)
        #expect(rects.allSatisfy { $0.width > 0 && $0.height > 0 && $0.minX >= 0 && $0.minY >= 0 })
    }

    @Test("Minimize -> focus another window -> deminiaturize retains dimming level and restores overlay")
    func minimizeFocusOtherDeminiaturizeRetainsLevel() {
        let perm = EdgeMockPermissions()
        let tracker = EdgeMockTracker()
        let list = EdgeMockWindowList()
        let factory = EdgeMockOverlayFactory()
        let hotKeys = EdgeMockHotKeys()
        let controller = DimmerController(
            permissionChecker: perm,
            windowTracker: tracker,
            windowListProvider: list,
            overlayFactory: factory,
            hotKeyService: hotKeys,
            trustPollInterval: 0,
            reconcileInterval: 0
        )

        let winA = WindowSnapshot(
            id: WindowIdentifier(pid: 101, axElementHash: 1),
            pid: 101,
            windowNumber: 10,
            quartzFrame: CGRect(x: 100, y: 100, width: 400, height: 300),
            isFocused: true
        )
        let winB = WindowSnapshot(
            id: WindowIdentifier(pid: 102, axElementHash: 2),
            pid: 102,
            windowNumber: 20,
            quartzFrame: CGRect(x: 200, y: 200, width: 400, height: 300),
            isFocused: true
        )
        list.windows = [
            OnScreenWindowInfo(windowNumber: 10, ownerPID: 101, layer: 0, alpha: 1.0, quartzBounds: winA.quartzFrame),
            OnScreenWindowInfo(windowNumber: 20, ownerPID: 102, layer: 0, alpha: 1.0, quartzBounds: winB.quartzFrame),
        ]
        tracker.focusedWindow = winA

        controller.start()
        defer { controller.stop() }

        controller.setActiveWindowOpacity(0.6)
        let overlayA = factory.created[0]
        #expect(overlayA.isVisible == true)

        controller.handleWindowEvent(.windowMinimized(winA.id))
        #expect(overlayA.isVisible == false)

        controller.handleWindowEvent(.focusedWindowChanged(winB))
        #expect(controller.activeTargetWindow?.id == winB.id)
        #expect(controller.activeDimmingOpacity == 0.0)

        controller.handleWindowEvent(.windowDeminiaturized(winA))
        #expect(overlayA.isVisible == true)
        #expect(overlayA.currentOpacity == 0.6)
        #expect(controller.trackedWindows[winA.id]?.opacity == 0.6)
    }

    @Test("applicationTerminated while active window is dimmed closes overlays and clears active target")
    func applicationTerminatedWhileActiveDimmed() {
        let perm = EdgeMockPermissions()
        let tracker = EdgeMockTracker()
        let list = EdgeMockWindowList()
        let factory = EdgeMockOverlayFactory()
        let hotKeys = EdgeMockHotKeys()
        let controller = DimmerController(
            permissionChecker: perm,
            windowTracker: tracker,
            windowListProvider: list,
            overlayFactory: factory,
            hotKeyService: hotKeys,
            trustPollInterval: 0,
            reconcileInterval: 0
        )

        let winA = WindowSnapshot(
            id: WindowIdentifier(pid: 301, axElementHash: 11),
            pid: 301,
            windowNumber: 31,
            quartzFrame: CGRect(x: 50, y: 50, width: 400, height: 300),
            isFocused: true
        )
        list.windows = [
            OnScreenWindowInfo(windowNumber: 31, ownerPID: 301, layer: 0, alpha: 1.0, quartzBounds: winA.quartzFrame),
        ]
        tracker.focusedWindow = winA

        controller.start()
        defer { controller.stop() }

        controller.setActiveWindowOpacity(0.7)
        let overlayA = factory.created[0]
        #expect(overlayA.isVisible == true)

        controller.handleWindowEvent(.applicationTerminated(301))
        #expect(overlayA.closeCount == 1)
        #expect(overlayA.isVisible == false)
        #expect(controller.activeTargetWindow == nil)
        #expect(controller.activeDimmingOpacity == 0.0)
        #expect(controller.dimmedWindowCount == 0)
        #expect(controller.trackedWindows.isEmpty)
    }

    @Test("Rapid start() / stop() cycles with live timers leave no active overlays or leaked timers")
    func rapidStartStopCyclesWithLiveTimers() {
        let perm = EdgeMockPermissions()
        let tracker = EdgeMockTracker()
        let list = EdgeMockWindowList()
        let factory = EdgeMockOverlayFactory()
        let hotKeys = EdgeMockHotKeys()
        let controller = DimmerController(
            permissionChecker: perm,
            windowTracker: tracker,
            windowListProvider: list,
            overlayFactory: factory,
            hotKeyService: hotKeys,
            trustPollInterval: 0.01,
            reconcileInterval: 0.01
        )

        let winA = WindowSnapshot(
            id: WindowIdentifier(pid: 401, axElementHash: 1),
            pid: 401,
            windowNumber: 41,
            quartzFrame: CGRect(x: 80, y: 80, width: 400, height: 300),
            isFocused: true
        )
        tracker.focusedWindow = winA
        list.windows = [
            OnScreenWindowInfo(windowNumber: 41, ownerPID: 401, layer: 0, alpha: 1.0, quartzBounds: winA.quartzFrame),
        ]

        for index in 0..<15 {
            perm.trusted = (index % 2 == 0)
            controller.start()
            if perm.trusted {
                controller.setActiveWindowOpacity(0.4)
            }
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.012))
            controller.stop()
        }

        perm.trusted = true
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.03))

        #expect(controller.hotKeysRegistered == false)
        #expect(factory.created.allSatisfy { !$0.isVisible })
        let totalClosed = factory.created.reduce(0) { $0 + $1.closeCount }
        #expect(totalClosed == factory.created.count)
    }

    @Test("Stage Manager shrunk thumbnail hides overlay and restoring full bounds brings overlay back")
    func stageManagerShrunkThumbnailHidesAndRestoresOverlay() {
        let perm = EdgeMockPermissions()
        let tracker = EdgeMockTracker()
        let list = EdgeMockWindowList()
        let factory = EdgeMockOverlayFactory()
        let hotKeys = EdgeMockHotKeys()
        let controller = DimmerController(
            permissionChecker: perm,
            windowTracker: tracker,
            windowListProvider: list,
            overlayFactory: factory,
            hotKeyService: hotKeys,
            trustPollInterval: 0,
            reconcileInterval: 0
        )

        let fullFrame = CGRect(x: 780, y: 68, width: 920, height: 1040)
        let safariWin = WindowSnapshot(
            id: WindowIdentifier(pid: 83645, axElementHash: 77),
            pid: 83645,
            windowNumber: 18487,
            quartzFrame: fullFrame,
            isFocused: true
        )
        list.windows = [
            OnScreenWindowInfo(windowNumber: 18487, ownerPID: 83645, layer: 0, alpha: 1.0, quartzBounds: fullFrame),
        ]
        tracker.focusedWindow = safariWin

        controller.start()
        defer { controller.stop() }

        controller.setActiveWindowOpacity(0.5)
        let overlay = factory.created[0]
        #expect(overlay.isVisible == true)

        // Stage Manager shelves Safari into the left strip thumbnail with same CGWindowID
        let stripThumbnail = CGRect(x: 16, y: 679, width: 90, height: 160)
        list.windows = [
            OnScreenWindowInfo(windowNumber: 18487, ownerPID: 83645, layer: 0, alpha: 1.0, quartzBounds: stripThumbnail),
        ]
        controller.handleWindowEvent(.focusedWindowChanged(nil))
        #expect(overlay.isVisible == false)

        // Bringing Safari back from Stage Manager restores full bounds and overlay
        list.windows = [
            OnScreenWindowInfo(windowNumber: 18487, ownerPID: 83645, layer: 0, alpha: 1.0, quartzBounds: fullFrame),
        ]
        controller.handleWindowEvent(.focusedWindowChanged(safariWin))
        #expect(overlay.isVisible == true)
        #expect(overlay.currentOpacity == 0.5)
    }

    @Test("reconcileAllOverlays tracks live CGWindowBounds drag movement and checks native z-order adjacency")
    func liveDragTrackingAndNativeZOrderCheck() {
        let perm = EdgeMockPermissions()
        let tracker = EdgeMockTracker()
        let list = EdgeMockWindowList()
        let factory = EdgeMockOverlayFactory()
        let hotKeys = EdgeMockHotKeys()
        let controller = DimmerController(
            permissionChecker: perm,
            windowTracker: tracker,
            windowListProvider: list,
            overlayFactory: factory,
            hotKeyService: hotKeys,
            trustPollInterval: 0,
            reconcileInterval: 0
        )

        let initialFrame = CGRect(x: 100, y: 100, width: 600, height: 400)
        let win = WindowSnapshot(
            id: WindowIdentifier(pid: 500, axElementHash: 5),
            pid: 500,
            windowNumber: 55,
            quartzFrame: initialFrame,
            isFocused: true
        )
        list.windows = [
            OnScreenWindowInfo(windowNumber: 55, ownerPID: 500, layer: 0, alpha: 1.0, quartzBounds: initialFrame),
        ]
        tracker.focusedWindow = win

        controller.start()
        defer { controller.stop() }

        controller.setActiveWindowOpacity(0.4)
        let overlay = factory.created[0]
        #expect(overlay.currentFrame == CGRect(x: 100, y: 500, width: 600, height: 400))

        // Window dragged by user (same size, new origin) without AX notification yet
        let draggedFrame = CGRect(x: 320, y: 180, width: 600, height: 400)
        list.windows = [
            OnScreenWindowInfo(windowNumber: 55, ownerPID: 500, layer: 0, alpha: 1.0, quartzBounds: draggedFrame),
        ]
        controller.reconcileAllOverlays()

        #expect(overlay.isVisible == true)
        #expect(overlay.currentFrame == CGRect(x: 320, y: 420, width: 600, height: 400))

        // Verify isOrderedDirectlyAbove helper
        let stackedCorrectly = [
            OnScreenWindowInfo(windowNumber: 900, ownerPID: 9999, layer: 0, alpha: 1.0, quartzBounds: draggedFrame),
            OnScreenWindowInfo(windowNumber: 55, ownerPID: 500, layer: 0, alpha: 1.0, quartzBounds: draggedFrame),
        ]
        #expect(OcclusionCalculator.isOrderedDirectlyAbove(overlayWindowNumber: 900, targetWindowNumber: 55, onScreenWindows: stackedCorrectly) == true)

        let occludedBetween = [
            OnScreenWindowInfo(windowNumber: 900, ownerPID: 9999, layer: 0, alpha: 1.0, quartzBounds: draggedFrame),
            OnScreenWindowInfo(windowNumber: 77, ownerPID: 600, layer: 0, alpha: 1.0, quartzBounds: draggedFrame),
            OnScreenWindowInfo(windowNumber: 55, ownerPID: 500, layer: 0, alpha: 1.0, quartzBounds: draggedFrame),
        ]
        #expect(OcclusionCalculator.isOrderedDirectlyAbove(overlayWindowNumber: 900, targetWindowNumber: 55, onScreenWindows: occludedBetween) == false)

        // Fast drag regression: stale AX move event arrives with nil windowNumber & 80pt-behind frame
        // Must preserve known windowNumber (55), stay visible (no flicker), and snap to live CGWindowBounds!
        let liveFastFrame = CGRect(x: 520, y: 240, width: 600, height: 400)
        list.windows = [
            OnScreenWindowInfo(windowNumber: 55, ownerPID: 500, layer: 0, alpha: 1.0, quartzBounds: liveFastFrame),
        ]
        let staleAXMove = WindowSnapshot(
            id: win.id,
            pid: 500,
            windowNumber: nil,
            quartzFrame: CGRect(x: 420, y: 200, width: 600, height: 400),
            isFocused: true
        )
        controller.handleWindowEvent(.windowMovedOrResized(staleAXMove))
        #expect(overlay.isVisible == true)
        #expect(controller.trackedWindows[win.id]?.snapshot.windowNumber == 55)
        #expect(overlay.currentFrame == CGRect(x: 520, y: 360, width: 600, height: 400))
    }
}
