import Combine
import CoreGraphics
import Foundation

@MainActor
public final class DimmerController: ObservableObject {
    @Published public private(set) var isAccessibilityTrusted: Bool
    @Published public private(set) var activeTargetWindow: WindowSnapshot?
    @Published public private(set) var activeDimmingOpacity: Double = 0.0
    @Published public private(set) var warmth: Double = 0.0
    @Published public private(set) var cornerRadius: Double = 16.0
    @Published public private(set) var trackedWindows: [WindowIdentifier: TrackedWindowState] = [:]
    @Published public private(set) var hotKeysRegistered: Bool = false

    public var dimmedWindowCount: Int {
        trackedWindows.values.filter { $0.opacity > 0 }.count
    }

    public let configuration: DimmingConfiguration
    public var onPermissionRequired: (@MainActor () -> Void)?

    private let permissionChecker: any PermissionChecking
    private let windowTracker: any AccessibilityWindowTracking
    private let windowListProvider: any WindowListProviding
    private let overlayFactory: any OverlayWindowFactory
    private let hotKeyService: any HotKeyRegistering
    private let trustPollInterval: TimeInterval
    private let reconcileInterval: TimeInterval
    private let boostReconcileInterval: TimeInterval

    private var overlays: [WindowIdentifier: any OverlayWindowControlling] = [:]
    private var trustPollTimer: Timer?
    private var reconcileTimer: Timer?
    private var currentReconcileTimerInterval: TimeInterval = 0
    private var boostUntil: Date = .distantPast
    private var lastTrustCheckTimestamp: CFAbsoluteTime = 0
    private var lastImmediateSyncTimestamp: CFAbsoluteTime = 0
    private var isStarted: Bool = false

    public init(
        permissionChecker: any PermissionChecking,
        windowTracker: any AccessibilityWindowTracking,
        windowListProvider: any WindowListProviding,
        overlayFactory: any OverlayWindowFactory,
        hotKeyService: any HotKeyRegistering,
        configuration: DimmingConfiguration = DimmingConfiguration(),
        trustPollInterval: TimeInterval = 1.5,
        reconcileInterval: TimeInterval = 0.10,
        boostReconcileInterval: TimeInterval = 1.0 / 120.0
    ) {
        self.permissionChecker = permissionChecker
        self.windowTracker = windowTracker
        self.windowListProvider = windowListProvider
        self.overlayFactory = overlayFactory
        self.hotKeyService = hotKeyService
        self.configuration = configuration
        self.trustPollInterval = trustPollInterval
        self.reconcileInterval = reconcileInterval
        self.boostReconcileInterval = boostReconcileInterval
        self.isAccessibilityTrusted = permissionChecker.isAccessibilityTrusted(prompt: false)

        wireServiceCallbacks()
    }

    /// Temporarily switches overlay tracking to high-frequency (up to 120Hz) polling
    /// during active mouse drags, window moves, or focus switches.
    public func boostTracking(for duration: TimeInterval = 0.45) {
        guard isStarted, isAccessibilityTrusted, reconcileInterval > 0, dimmedWindowCount > 0 else {
            return
        }
        let targetDate = Date().addingTimeInterval(max(0.05, duration))
        if targetDate > boostUntil {
            boostUntil = targetDate
        }
        updateReconcileTimer()
    }

    /// Ultra-fast drag synchronization (~0.14ms single-window CGWindowBounds query)
    /// called directly from global mouse-drag events for zero timer-wait latency.
    public func syncActiveWindowDragImmediately(boostDuration: TimeInterval = 0.45) {
        guard isStarted, isAccessibilityTrusted, dimmedWindowCount > 0 else {
            return
        }
        boostTracking(for: boostDuration)

        if let active = activeTargetWindow,
           var state = trackedWindows[active.id],
           state.opacity > 0,
           !state.snapshot.isMinimized,
           !state.snapshot.isHidden,
           let windowNumber = state.snapshot.windowNumber,
           let overlay = overlays[active.id],
           overlay.isVisible,
           let liveBounds = windowListProvider.windowBounds(for: windowNumber),
           OcclusionCalculator.isSizeConsistent(
               onScreenBounds: liveBounds,
               expectedQuartzFrame: state.snapshot.quartzFrame,
               tolerance: 4.0
           ) {
            if liveBounds != state.snapshot.quartzFrame {
                let updated = WindowSnapshot(
                    id: state.snapshot.id,
                    pid: state.snapshot.pid,
                    windowNumber: windowNumber,
                    quartzFrame: liveBounds,
                    isMinimized: false,
                    isHidden: false,
                    isFocused: state.snapshot.isFocused
                )
                state.snapshot = updated
                trackedWindows[active.id] = state
                activeTargetWindow = updated

                if let cocoaFrame = CoordinateConverter.quartzToCocoa(
                    liveBounds,
                    primaryScreenHeight: windowListProvider.primaryScreenHeight
                ) {
                    let appearance = DimmingAppearance(
                        opacity: DimmingLevelMath.clamp(
                            state.opacity,
                            min: configuration.minOpacity,
                            max: configuration.maxOpacity
                        ),
                        warmth: warmth,
                        cornerRadius: cornerRadius
                    )
                    overlay.update(
                        cocoaFrame: cocoaFrame,
                        appearance: appearance,
                        occlusionLocalRects: overlay.currentOcclusionRects,
                        occlusionCutoutFrames: [],
                        relativeToWindowNumber: windowNumber,
                        isFrontmost: true,
                        needsReorder: false
                    )
                }
            }
            return
        }

        // Fallback to full reconcile (e.g. resizing or dragging another window across a dimmed window)
        let now = CFAbsoluteTimeGetCurrent()
        guard now - lastImmediateSyncTimestamp >= 0.004 else {
            return
        }
        lastImmediateSyncTimestamp = now
        reconcileOverlaysCore(checkTrustImmediately: false)
    }

    /// Pre-emptively promotes a dimmed window's overlay to layer 1 right as the user clicks
    /// on its exposed area (from a head-inserted HID mouse-down tap), preventing the 1-frame
    /// flash when WindowServer raises the clicked window to the front of layer 0.
    public func handlePreClick(atQuartzPoint quartzPoint: CGPoint) {
        guard isStarted, isAccessibilityTrusted, dimmedWindowCount > 0 else {
            return
        }
        boostTracking(for: 0.5)

        let onScreenWindows = windowListProvider.onScreenLayerZeroWindows()
        let selfPID = windowListProvider.selfPID
        guard let clickedWindowNumber = OcclusionCalculator.frontmostExternalWindowNumber(
            atQuartzPoint: quartzPoint,
            selfPID: selfPID,
            onScreenWindows: onScreenWindows
        ) else {
            return
        }

        for (id, state) in trackedWindows where state.opacity > 0 {
            if state.snapshot.windowNumber == clickedWindowNumber,
               let overlay = overlays[id],
               overlay.isVisible,
               let cocoaFrame = CoordinateConverter.quartzToCocoa(
                   state.snapshot.quartzFrame,
                   primaryScreenHeight: windowListProvider.primaryScreenHeight
               ) {
                let appearance = DimmingAppearance(
                    opacity: DimmingLevelMath.clamp(
                        state.opacity,
                        min: configuration.minOpacity,
                        max: configuration.maxOpacity
                    ),
                    warmth: warmth,
                    cornerRadius: cornerRadius
                )
                overlay.update(
                    cocoaFrame: cocoaFrame,
                    appearance: appearance,
                    occlusionLocalRects: [],
                    occlusionCutoutFrames: [],
                    relativeToWindowNumber: clickedWindowNumber,
                    isFrontmost: true,
                    needsReorder: false
                )
                break
            }
        }
    }

    /// Immediately reconciles overlays on click/focus events without waiting for the next timer tick.
    public func syncOverlaysImmediately(boostDuration: TimeInterval = 0.45) {
        guard isStarted, isAccessibilityTrusted, dimmedWindowCount > 0 else {
            return
        }
        boostTracking(for: boostDuration)
        let now = CFAbsoluteTimeGetCurrent()
        guard now - lastImmediateSyncTimestamp >= 0.004 else {
            return
        }
        lastImmediateSyncTimestamp = now
        reconcileOverlaysCore(checkTrustImmediately: false)
    }

    public func start() {
        isStarted = true
        wireServiceCallbacks()
        hotKeysRegistered = hotKeyService.registerDefaults()

        let nowTrusted = permissionChecker.isAccessibilityTrusted(prompt: false)
        isAccessibilityTrusted = nowTrusted

        if nowTrusted {
            invalidateTrustPollTimer()
            windowTracker.startTracking()
            if let focused = windowTracker.currentFocusedExternalWindow() {
                applyFocusedWindow(focused)
            }
            reconcileVisibleOverlays()
            updateReconcileTimer()
        } else {
            scheduleTrustPollTimerIfNeeded()
        }
    }

    public func stop() {
        isStarted = false
        invalidateTrustPollTimer()
        invalidateReconcileTimer()
        windowTracker.stopTracking()
        windowTracker.onEvent = nil
        hotKeyService.unregisterAll()
        hotKeyService.onHotKey = nil
        hotKeysRegistered = false

        for overlay in overlays.values {
            overlay.close()
        }
        overlays.removeAll()
    }

    public func requestAccessibilityPermission() {
        let wasTrusted = isAccessibilityTrusted
        let nowTrusted = permissionChecker.isAccessibilityTrusted(prompt: true)
        isAccessibilityTrusted = nowTrusted

        if nowTrusted {
            invalidateTrustPollTimer()
            if !wasTrusted || isStarted {
                windowTracker.startTracking()
                if activeTargetWindow == nil, let focused = windowTracker.currentFocusedExternalWindow() {
                    applyFocusedWindow(focused)
                }
                reconcileAllOverlays()
            }
        } else {
            permissionChecker.openAccessibilitySettings()
            if wasTrusted {
                handleTrustRevoked()
            } else {
                scheduleTrustPollTimerIfNeeded()
            }
        }
    }

    public func refreshAccessibilityTrust() {
        let wasTrusted = isAccessibilityTrusted
        let nowTrusted = permissionChecker.isAccessibilityTrusted(prompt: false)
        isAccessibilityTrusted = nowTrusted

        if !wasTrusted && nowTrusted {
            invalidateTrustPollTimer()
            windowTracker.startTracking()
            if let focused = windowTracker.currentFocusedExternalWindow() {
                applyFocusedWindow(focused)
            }
            reconcileVisibleOverlays()
            updateReconcileTimer()
        } else if wasTrusted && !nowTrusted {
            handleTrustRevoked()
        } else if !nowTrusted {
            scheduleTrustPollTimerIfNeeded()
        }
    }

    public func handleHotKey(_ action: HotKeyAction) {
        guard isAccessibilityTrusted else {
            onPermissionRequired?()
            return
        }
        guard let target = resolveActiveTarget() else {
            activeDimmingOpacity = 0.0
            return
        }

        let existing = trackedWindows[target.id]
        let currentOpacity = existing?.opacity ?? 0.0

        switch action {
        case .dimMore:
            let nextOpacity = DimmingLevelMath.stepDownBrightness(from: currentOpacity, config: configuration)
            applyOpacity(nextOpacity, to: target, updateLastNonZero: true)
        case .dimLess:
            let nextOpacity = DimmingLevelMath.stepUpBrightness(from: currentOpacity, config: configuration)
            applyOpacity(nextOpacity, to: target, updateLastNonZero: nextOpacity > 0)
        case .toggleDim:
            if currentOpacity > 0 {
                var state = existing ?? TrackedWindowState(snapshot: target)
                state.snapshot = target
                state.lastNonZeroOpacity = currentOpacity
                state.opacity = 0.0
                trackedWindows[target.id] = state
                activeDimmingOpacity = 0.0
                overlays[target.id]?.hide()
                updateReconcileTimer()
            } else {
                let fallback = DimmingLevelMath.clamp(
                    existing?.lastNonZeroOpacity ?? configuration.step,
                    min: configuration.minOpacity,
                    max: configuration.maxOpacity
                )
                applyOpacity(fallback, to: target, updateLastNonZero: true)
            }
        }
    }

    public func setActiveWindowOpacity(_ newOpacity: Double) {
        guard isAccessibilityTrusted else {
            activeDimmingOpacity = 0.0
            return
        }
        guard let target = resolveActiveTarget() else {
            activeDimmingOpacity = 0.0
            return
        }

        let clamped = DimmingLevelMath.clamp(
            newOpacity,
            min: configuration.minOpacity,
            max: configuration.maxOpacity
        )
        applyOpacity(clamped, to: target, updateLastNonZero: clamped > 0)
    }

    public func setWarmth(_ newWarmth: Double) {
        warmth = DimmingLevelMath.clampWarmth(newWarmth)
        refreshVisibleOverlayAppearances()
    }

    public func setCornerRadius(_ newRadius: Double) {
        let clamped = newRadius.isFinite ? min(max(newRadius, 0.0), 32.0) : 16.0
        cornerRadius = clamped
        refreshVisibleOverlayAppearances()
    }

    private func refreshVisibleOverlayAppearances() {
        let onScreenWindows = windowListProvider.onScreenLayerZeroWindows()
        let primaryHeight = windowListProvider.primaryScreenHeight
        let selfPID = windowListProvider.selfPID

        for (id, overlay) in overlays where overlay.isVisible {
            if let state = trackedWindows[id], state.opacity > 0 {
                updateOverlay(
                    for: id,
                    state: state,
                    onScreenWindows: onScreenWindows,
                    primaryScreenHeight: primaryHeight,
                    selfPID: selfPID
                )
            }
        }
    }

    public func clearActiveWindow() {
        guard let target = activeTargetWindow else {
            activeDimmingOpacity = 0.0
            return
        }

        if var state = trackedWindows[target.id] {
            state.opacity = 0.0
            state.lastNonZeroOpacity = nil
            trackedWindows[target.id] = state
        }

        if let overlay = overlays.removeValue(forKey: target.id) {
            overlay.close()
        }

        activeDimmingOpacity = 0.0
        updateReconcileTimer()
    }

    public func clearAllWindows() {
        for id in Array(trackedWindows.keys) {
            trackedWindows[id]?.opacity = 0.0
            trackedWindows[id]?.lastNonZeroOpacity = nil
        }

        for overlay in overlays.values {
            overlay.close()
        }
        overlays.removeAll()
        activeDimmingOpacity = 0.0
        updateReconcileTimer()
    }

    public func handleWindowEvent(_ event: WindowEvent) {
        switch event {
        case .focusedWindowChanged(let snapshot):
            if let snapshot {
                applyFocusedWindow(snapshot)
            } else if let current = activeTargetWindow,
                      let state = trackedWindows[current.id],
                      !state.snapshot.isMinimized {
                activeTargetWindow = state.snapshot
                activeDimmingOpacity = state.opacity
            } else {
                activeTargetWindow = nil
                activeDimmingOpacity = 0.0
            }
            if dimmedWindowCount > 0 {
                boostTracking(for: 0.45)
            }
            reconcileVisibleOverlays()

        case .windowMovedOrResized(let snapshot):
            let existing = trackedWindows[snapshot.id]
            let preservedWindowNumber = snapshot.windowNumber ?? existing?.snapshot.windowNumber
            let mergedSnapshot = WindowSnapshot(
                id: snapshot.id,
                pid: snapshot.pid,
                windowNumber: preservedWindowNumber,
                quartzFrame: snapshot.quartzFrame,
                isMinimized: snapshot.isMinimized,
                isHidden: snapshot.isHidden,
                isFocused: snapshot.isFocused
            )
            var state = existing ?? TrackedWindowState(snapshot: mergedSnapshot)
            state.snapshot = mergedSnapshot
            trackedWindows[snapshot.id] = state

            if activeTargetWindow?.id == snapshot.id {
                activeTargetWindow = mergedSnapshot
                activeDimmingOpacity = state.opacity
            }

            if dimmedWindowCount > 0 {
                boostTracking(for: 0.45)
                reconcileVisibleOverlays()
            }

        case .windowMinimized(let id):
            if var state = trackedWindows[id] {
                let updatedSnapshot = WindowSnapshot(
                    id: state.snapshot.id,
                    pid: state.snapshot.pid,
                    windowNumber: state.snapshot.windowNumber,
                    quartzFrame: state.snapshot.quartzFrame,
                    isMinimized: true,
                    isHidden: state.snapshot.isHidden,
                    isFocused: false
                )
                state.snapshot = updatedSnapshot
                trackedWindows[id] = state
                if activeTargetWindow?.id == id {
                    activeTargetWindow = updatedSnapshot
                }
            }
            overlays[id]?.hide()
            if dimmedWindowCount > 0 {
                reconcileVisibleOverlays()
            }

        case .windowDeminiaturized(let snapshot):
            let updatedSnapshot = WindowSnapshot(
                id: snapshot.id,
                pid: snapshot.pid,
                windowNumber: snapshot.windowNumber,
                quartzFrame: snapshot.quartzFrame,
                isMinimized: false,
                isHidden: snapshot.isHidden,
                isFocused: snapshot.isFocused
            )
            var state = trackedWindows[updatedSnapshot.id] ?? TrackedWindowState(snapshot: updatedSnapshot)
            state.snapshot = updatedSnapshot
            trackedWindows[updatedSnapshot.id] = state

            if activeTargetWindow?.id == updatedSnapshot.id {
                activeTargetWindow = updatedSnapshot
            }
            if dimmedWindowCount > 0 {
                reconcileVisibleOverlays()
            }

        case .windowClosed(let id):
            if let overlay = overlays.removeValue(forKey: id) {
                overlay.close()
            }
            trackedWindows.removeValue(forKey: id)
            if activeTargetWindow?.id == id {
                activeTargetWindow = nil
                activeDimmingOpacity = 0.0
            }
            updateReconcileTimer()
            if dimmedWindowCount > 0 {
                reconcileVisibleOverlays()
            }

        case .applicationHidden(let pid):
            for id in Array(trackedWindows.keys) where trackedWindows[id]?.snapshot.pid == pid {
                if var state = trackedWindows[id] {
                    let updatedSnapshot = WindowSnapshot(
                        id: state.snapshot.id,
                        pid: state.snapshot.pid,
                        windowNumber: state.snapshot.windowNumber,
                        quartzFrame: state.snapshot.quartzFrame,
                        isMinimized: state.snapshot.isMinimized,
                        isHidden: true,
                        isFocused: false
                    )
                    state.snapshot = updatedSnapshot
                    trackedWindows[id] = state
                    if activeTargetWindow?.id == id {
                        activeTargetWindow = updatedSnapshot
                    }
                }
                overlays[id]?.hide()
            }
            if dimmedWindowCount > 0 {
                reconcileVisibleOverlays()
            }

        case .applicationShown(let pid):
            for id in Array(trackedWindows.keys) where trackedWindows[id]?.snapshot.pid == pid {
                if var state = trackedWindows[id] {
                    let updatedSnapshot = WindowSnapshot(
                        id: state.snapshot.id,
                        pid: state.snapshot.pid,
                        windowNumber: state.snapshot.windowNumber,
                        quartzFrame: state.snapshot.quartzFrame,
                        isMinimized: state.snapshot.isMinimized,
                        isHidden: false,
                        isFocused: state.snapshot.isFocused
                    )
                    state.snapshot = updatedSnapshot
                    trackedWindows[id] = state
                    if activeTargetWindow?.id == id {
                        activeTargetWindow = updatedSnapshot
                    }
                }
            }
            if dimmedWindowCount > 0 {
                reconcileVisibleOverlays()
            }

        case .applicationTerminated(let pid):
            let idsToRemove = Set(
                trackedWindows.keys.filter { trackedWindows[$0]?.snapshot.pid == pid }
                    + overlays.keys.filter { $0.pid == pid }
            )
            for id in idsToRemove {
                if let overlay = overlays.removeValue(forKey: id) {
                    overlay.close()
                }
                trackedWindows.removeValue(forKey: id)
            }
            if activeTargetWindow?.pid == pid {
                activeTargetWindow = nil
                activeDimmingOpacity = 0.0
            }
            updateReconcileTimer()
            if dimmedWindowCount > 0 {
                reconcileVisibleOverlays()
            }

        case .activeSpaceChanged:
            if dimmedWindowCount > 0 {
                boostTracking(for: 0.45)
            }
            reconcileVisibleOverlays()
        }
    }

    public func reconcileAllOverlays() {
        reconcileOverlaysCore(checkTrustImmediately: true)
    }

    private func reconcileTick() {
        reconcileOverlaysCore(checkTrustImmediately: false)
    }

    private func reconcileOverlaysCore(checkTrustImmediately: Bool) {
        let now = CFAbsoluteTimeGetCurrent()
        if checkTrustImmediately || (now - lastTrustCheckTimestamp >= 1.5) {
            lastTrustCheckTimestamp = now
            refreshAccessibilityTrust()
        }
        guard isAccessibilityTrusted else {
            return
        }

        let dimmedIDs = trackedWindows.compactMap { id, state in
            state.opacity > 0 ? id : nil
        }
        guard !dimmedIDs.isEmpty else {
            updateReconcileTimer()
            return
        }

        let onScreenWindows = windowListProvider.onScreenLayerZeroWindows()
        let primaryHeight = windowListProvider.primaryScreenHeight
        let selfPID = windowListProvider.selfPID
        var sawLiveMotion = false

        for id in dimmedIDs {
            guard var state = trackedWindows[id], state.opacity > 0 else {
                continue
            }

            if state.snapshot.isMinimized || state.snapshot.isHidden {
                overlays[id]?.hide()
                continue
            }

            if let entry = OcclusionCalculator.matchingOnScreenWindow(
                windowNumber: state.snapshot.windowNumber,
                pid: state.snapshot.pid,
                quartzFrame: state.snapshot.quartzFrame,
                onScreenWindows: onScreenWindows
            ) {
                if OcclusionCalculator.isSizeConsistent(
                    onScreenBounds: entry.quartzBounds,
                    expectedQuartzFrame: state.snapshot.quartzFrame,
                    tolerance: 4.0
                ) {
                    // Pure translation (or stationary): track live CGWindowBounds directly
                    if state.snapshot.quartzFrame != entry.quartzBounds
                        || state.snapshot.windowNumber != entry.windowNumber {
                        let liveSnapshot = WindowSnapshot(
                            id: state.snapshot.id,
                            pid: state.snapshot.pid,
                            windowNumber: entry.windowNumber,
                            quartzFrame: entry.quartzBounds,
                            isMinimized: state.snapshot.isMinimized,
                            isHidden: state.snapshot.isHidden,
                            isFocused: state.snapshot.isFocused
                        )
                        state.snapshot = liveSnapshot
                        trackedWindows[id] = state
                        if activeTargetWindow?.id == id {
                            activeTargetWindow = liveSnapshot
                        }
                        sawLiveMotion = true
                    }
                } else {
                    // Size changed (>4pt): verify against real AX size so Stage Manager / Mission Control
                    // animated shrinking is caught immediately on frame 1 without overwriting the true AX size.
                    if let refreshed = windowTracker.refreshWindow(id) {
                        if refreshed.isMinimized || refreshed.isHidden {
                            state.snapshot = refreshed
                            trackedWindows[id] = state
                            if activeTargetWindow?.id == id {
                                activeTargetWindow = refreshed
                            }
                            overlays[id]?.hide()
                            continue
                        }
                        if OcclusionCalculator.isSizeConsistent(
                            onScreenBounds: entry.quartzBounds,
                            expectedQuartzFrame: refreshed.quartzFrame,
                            tolerance: 8.0
                        ) {
                            let liveSnapshot = WindowSnapshot(
                                id: refreshed.id,
                                pid: refreshed.pid,
                                windowNumber: entry.windowNumber,
                                quartzFrame: entry.quartzBounds,
                                isMinimized: false,
                                isHidden: false,
                                isFocused: refreshed.isFocused
                            )
                            state.snapshot = liveSnapshot
                            trackedWindows[id] = state
                            if activeTargetWindow?.id == id {
                                activeTargetWindow = liveSnapshot
                            }
                            sawLiveMotion = true
                        } else {
                            // Stage Manager / Mission Control animation or strip thumbnail -> hide without mutating AX size
                            overlays[id]?.hide()
                            continue
                        }
                    } else {
                        handleWindowEvent(.windowClosed(id))
                        continue
                    }
                }
            } else {
                if let refreshed = windowTracker.refreshWindow(id) {
                    state.snapshot = refreshed
                    trackedWindows[id] = state
                    if activeTargetWindow?.id == id {
                        activeTargetWindow = refreshed
                    }
                    if refreshed.isMinimized || refreshed.isHidden {
                        overlays[id]?.hide()
                        continue
                    }
                    let refreshedOnScreen = OcclusionCalculator.isWindowOnScreen(
                        windowNumber: refreshed.windowNumber,
                        pid: refreshed.pid,
                        quartzFrame: refreshed.quartzFrame,
                        onScreenWindows: onScreenWindows
                    )
                    if !refreshedOnScreen {
                        overlays[id]?.hide()
                        continue
                    }
                } else {
                    handleWindowEvent(.windowClosed(id))
                    continue
                }
            }

            updateOverlay(
                for: id,
                state: state,
                onScreenWindows: onScreenWindows,
                primaryScreenHeight: primaryHeight,
                selfPID: selfPID
            )
        }

        if sawLiveMotion, reconcileInterval > 0 {
            let extended = Date().addingTimeInterval(0.35)
            if extended > boostUntil {
                boostUntil = extended
            }
        }
        updateReconcileTimer()
    }

    // MARK: - Private Helpers

    private func wireServiceCallbacks() {
        windowTracker.onEvent = { [weak self] event in
            self?.handleWindowEvent(event)
        }
        hotKeyService.onHotKey = { [weak self] action in
            self?.handleHotKey(action)
        }
    }

    private func handleTrustRevoked() {
        windowTracker.stopTracking()
        for overlay in overlays.values {
            overlay.hide()
        }
        activeTargetWindow = nil
        activeDimmingOpacity = 0.0
        invalidateReconcileTimer()
        scheduleTrustPollTimerIfNeeded()
    }

    private func resolveActiveTarget() -> WindowSnapshot? {
        if let active = activeTargetWindow {
            return active
        }
        if let focused = windowTracker.currentFocusedExternalWindow() {
            applyFocusedWindow(focused)
            return focused
        }
        return nil
    }

    private func applyFocusedWindow(_ snapshot: WindowSnapshot) {
        if var existing = trackedWindows[snapshot.id] {
            let merged = WindowSnapshot(
                id: snapshot.id,
                pid: snapshot.pid,
                windowNumber: snapshot.windowNumber ?? existing.snapshot.windowNumber,
                quartzFrame: snapshot.quartzFrame,
                isMinimized: snapshot.isMinimized,
                isHidden: snapshot.isHidden,
                isFocused: snapshot.isFocused
            )
            activeTargetWindow = merged
            existing.snapshot = merged
            trackedWindows[snapshot.id] = existing
            activeDimmingOpacity = existing.opacity
        } else {
            activeTargetWindow = snapshot
            trackedWindows[snapshot.id] = TrackedWindowState(
                snapshot: snapshot,
                opacity: 0.0,
                lastNonZeroOpacity: nil
            )
            activeDimmingOpacity = 0.0
        }
    }

    private func applyOpacity(_ opacity: Double, to target: WindowSnapshot, updateLastNonZero: Bool) {
        var state = trackedWindows[target.id] ?? TrackedWindowState(snapshot: target)
        state.snapshot = target
        state.opacity = opacity
        if updateLastNonZero && opacity > 0 {
            state.lastNonZeroOpacity = opacity
        }
        trackedWindows[target.id] = state
        activeDimmingOpacity = opacity

        if opacity > 0 {
            syncSingleOverlay(for: target.id)
        } else {
            overlays[target.id]?.hide()
        }
        updateReconcileTimer()
    }

    private func syncSingleOverlay(for id: WindowIdentifier) {
        guard let state = trackedWindows[id], state.opacity > 0 else {
            overlays[id]?.hide()
            return
        }
        let onScreenWindows = windowListProvider.onScreenLayerZeroWindows()
        let primaryHeight = windowListProvider.primaryScreenHeight
        let selfPID = windowListProvider.selfPID
        updateOverlay(
            for: id,
            state: state,
            onScreenWindows: onScreenWindows,
            primaryScreenHeight: primaryHeight,
            selfPID: selfPID
        )
    }

    private func reconcileVisibleOverlays() {
        let dimmedIDs = trackedWindows.compactMap { id, state in
            state.opacity > 0 ? id : nil
        }
        guard !dimmedIDs.isEmpty else { return }

        let onScreenWindows = windowListProvider.onScreenLayerZeroWindows()
        let primaryHeight = windowListProvider.primaryScreenHeight
        let selfPID = windowListProvider.selfPID

        for id in dimmedIDs {
            guard var state = trackedWindows[id], state.opacity > 0 else {
                continue
            }
            if state.snapshot.isMinimized || state.snapshot.isHidden {
                overlays[id]?.hide()
                continue
            }
            if let entry = OcclusionCalculator.matchingOnScreenWindow(
                windowNumber: state.snapshot.windowNumber,
                pid: state.snapshot.pid,
                quartzFrame: state.snapshot.quartzFrame,
                onScreenWindows: onScreenWindows
            ), OcclusionCalculator.isSizeConsistent(
                onScreenBounds: entry.quartzBounds,
                expectedQuartzFrame: state.snapshot.quartzFrame,
                tolerance: 8.0
            ) {
                // Always prefer live WindowServer CGWindowBounds over potentially stale AX move frames
                if state.snapshot.quartzFrame != entry.quartzBounds
                    || state.snapshot.windowNumber != entry.windowNumber {
                    let liveSnapshot = WindowSnapshot(
                        id: state.snapshot.id,
                        pid: state.snapshot.pid,
                        windowNumber: entry.windowNumber,
                        quartzFrame: entry.quartzBounds,
                        isMinimized: state.snapshot.isMinimized,
                        isHidden: state.snapshot.isHidden,
                        isFocused: state.snapshot.isFocused
                    )
                    state.snapshot = liveSnapshot
                    trackedWindows[id] = state
                    if activeTargetWindow?.id == id {
                        activeTargetWindow = liveSnapshot
                    }
                }
                updateOverlay(
                    for: id,
                    state: state,
                    onScreenWindows: onScreenWindows,
                    primaryScreenHeight: primaryHeight,
                    selfPID: selfPID
                )
            } else {
                overlays[id]?.hide()
            }
        }
    }

    private func updateOverlay(
        for id: WindowIdentifier,
        state: TrackedWindowState,
        onScreenWindows: [OnScreenWindowInfo],
        primaryScreenHeight: CGFloat,
        selfPID: pid_t
    ) {
        guard state.opacity > 0,
              !state.snapshot.isMinimized,
              !state.snapshot.isHidden,
              let cocoaFrame = CoordinateConverter.quartzToCocoa(
                  state.snapshot.quartzFrame,
                  primaryScreenHeight: primaryScreenHeight
              )
        else {
            overlays[id]?.hide()
            return
        }

        let occlusionRects = OcclusionCalculator.occludingLocalRects(
            targetQuartzFrame: state.snapshot.quartzFrame,
            targetWindowNumber: state.snapshot.windowNumber,
            targetPID: state.snapshot.pid,
            selfPID: selfPID,
            onScreenWindows: onScreenWindows,
            primaryScreenHeight: primaryScreenHeight
        )

        let occlusionCutoutFrames = OcclusionCalculator.occludingUnclippedLocalFrames(
            targetQuartzFrame: state.snapshot.quartzFrame,
            targetWindowNumber: state.snapshot.windowNumber,
            targetPID: state.snapshot.pid,
            selfPID: selfPID,
            onScreenWindows: onScreenWindows
        )

        let appearance = DimmingAppearance(
            opacity: DimmingLevelMath.clamp(
                state.opacity,
                min: configuration.minOpacity,
                max: configuration.maxOpacity
            ),
            warmth: warmth,
            cornerRadius: cornerRadius
        )

        let overlay: any OverlayWindowControlling
        if let existing = overlays[id] {
            overlay = existing
        } else {
            let created = overlayFactory.makeOverlayWindow()
            overlays[id] = created
            overlay = created
        }

        let resolvedWindowNumber = state.snapshot.windowNumber
            ?? OcclusionCalculator.matchWindowNumber(
                pid: state.snapshot.pid,
                quartzFrame: state.snapshot.quartzFrame,
                onScreenWindows: onScreenWindows
            )

        let isFrontmost = occlusionRects.isEmpty

        overlay.update(
            cocoaFrame: cocoaFrame,
            appearance: appearance,
            occlusionLocalRects: occlusionRects,
            occlusionCutoutFrames: occlusionCutoutFrames,
            relativeToWindowNumber: resolvedWindowNumber,
            isFrontmost: isFrontmost,
            needsReorder: false
        )
    }

    private func scheduleTrustPollTimerIfNeeded() {
        guard isStarted, trustPollInterval > 0, trustPollTimer == nil else {
            return
        }
        let timer = Timer(timeInterval: trustPollInterval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshAccessibilityTrust()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        trustPollTimer = timer
    }

    private func invalidateTrustPollTimer() {
        trustPollTimer?.invalidate()
        trustPollTimer = nil
    }

    private func updateReconcileTimer() {
        let shouldRun = isStarted
            && isAccessibilityTrusted
            && reconcileInterval > 0
            && dimmedWindowCount > 0

        guard shouldRun else {
            invalidateReconcileTimer()
            return
        }

        let isBoosted = Date() < boostUntil && boostReconcileInterval > 0 && boostReconcileInterval < reconcileInterval
        let desiredInterval = isBoosted ? boostReconcileInterval : reconcileInterval

        if reconcileTimer != nil && abs(currentReconcileTimerInterval - desiredInterval) < 1e-6 {
            return
        }

        invalidateReconcileTimer()
        let timer = Timer(timeInterval: desiredInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.reconcileTick()
            }
        }
        timer.tolerance = isBoosted ? 0.0005 : 0.02
        RunLoop.main.add(timer, forMode: .common)
        reconcileTimer = timer
        currentReconcileTimerInterval = desiredInterval
    }

    private func invalidateReconcileTimer() {
        reconcileTimer?.invalidate()
        reconcileTimer = nil
        currentReconcileTimerInterval = 0
    }
}
