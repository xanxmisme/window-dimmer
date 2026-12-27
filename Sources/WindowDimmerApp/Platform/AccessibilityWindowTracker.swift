import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import WindowDimmerCore

@MainActor
public final class AccessibilityWindowTracker: AccessibilityWindowTracking {
    public var onEvent: (@MainActor (WindowEvent) -> Void)?

    private let selfPID: pid_t
    private let windowListProvider: any WindowListProviding

    private var observers: [pid_t: AXObserver] = [:]
    private var trackedElements: [WindowIdentifier: AXUIElement] = [:]
    private var lastKnownFrames: [WindowIdentifier: CGRect] = [:]
    private var lastKnownWindowNumbers: [WindowIdentifier: CGWindowID] = [:]
    private var workspaceObserverTokens: [NSObjectProtocol] = []
    private var isTracking: Bool = false

    private static let observedNotifications: [String] = [
        kAXFocusedWindowChangedNotification,
        kAXMainWindowChangedNotification,
        kAXWindowMovedNotification,
        kAXWindowResizedNotification,
        kAXWindowMiniaturizedNotification,
        kAXWindowDeminiaturizedNotification,
        kAXUIElementDestroyedNotification,
        kAXApplicationHiddenNotification,
        kAXApplicationShownNotification,
    ]

    public init(
        windowListProvider: any WindowListProviding,
        selfPID: pid_t = ProcessInfo.processInfo.processIdentifier
    ) {
        self.windowListProvider = windowListProvider
        self.selfPID = selfPID
    }

    public func startTracking() {
        guard !isTracking else { return }
        isTracking = true

        subscribeWorkspaceNotifications()

        if let frontApp = NSWorkspace.shared.frontmostApplication,
           frontApp.processIdentifier != selfPID {
            ensureObserver(for: frontApp.processIdentifier)
        }
    }

    public func stopTracking() {
        guard isTracking || !observers.isEmpty || !workspaceObserverTokens.isEmpty || !trackedElements.isEmpty else {
            return
        }
        isTracking = false

        let center = NSWorkspace.shared.notificationCenter
        for token in workspaceObserverTokens {
            center.removeObserver(token)
        }
        workspaceObserverTokens.removeAll()

        let mainRunLoop = CFRunLoopGetMain()
        for observer in observers.values {
            let source = AXObserverGetRunLoopSource(observer)
            CFRunLoopRemoveSource(mainRunLoop, source, .commonModes)
        }
        observers.removeAll()
        trackedElements.removeAll()
        lastKnownFrames.removeAll()
        lastKnownWindowNumbers.removeAll()
    }

    public func currentFocusedExternalWindow() -> WindowSnapshot? {
        guard let frontApp = NSWorkspace.shared.frontmostApplication,
              frontApp.processIdentifier != selfPID
        else {
            return nil
        }

        let pid = frontApp.processIdentifier
        if isTracking {
            ensureObserver(for: pid)
        }

        return focusedWindowSnapshot(for: frontApp, onScreenWindows: windowListProvider.onScreenLayerZeroWindows())
    }

    public func refreshWindow(_ id: WindowIdentifier) -> WindowSnapshot? {
        guard let element = trackedElements[id] else {
            return nil
        }

        if let role = copyStringAttribute(kAXRoleAttribute, from: element),
           role != kAXWindowRole {
            trackedElements.removeValue(forKey: id)
            lastKnownFrames.removeValue(forKey: id)
            lastKnownWindowNumbers.removeValue(forKey: id)
            return nil
        }

        let isMinimized = copyBoolAttribute(kAXMinimizedAttribute, from: element)
        let resolvedFrame: CGRect
        if let frame = copyWindowFrame(from: element) {
            lastKnownFrames[id] = frame
            resolvedFrame = frame
        } else if isMinimized == true, let cachedFrame = lastKnownFrames[id] {
            resolvedFrame = cachedFrame
        } else {
            trackedElements.removeValue(forKey: id)
            lastKnownFrames.removeValue(forKey: id)
            lastKnownWindowNumbers.removeValue(forKey: id)
            return nil
        }

        let runningApp = NSRunningApplication(processIdentifier: id.pid)
        let isHidden = runningApp?.isHidden ?? false
        let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let isFocused: Bool
        if frontPID == id.pid {
            let appElement = AXUIElementCreateApplication(id.pid)
            if let focusedElement = copyWindowElement(from: appElement) {
                isFocused = CFEqual(focusedElement, element)
            } else {
                isFocused = false
            }
        } else {
            isFocused = false
        }

        let minimized = isMinimized ?? false
        let onScreenWindows = windowListProvider.onScreenLayerZeroWindows()
        let matchedNumber = minimized || isHidden
            ? nil
            : OcclusionCalculator.matchWindowNumber(
                pid: id.pid,
                quartzFrame: resolvedFrame,
                onScreenWindows: onScreenWindows
            )
        if let matchedNumber {
            lastKnownWindowNumbers[id] = matchedNumber
        }
        let windowNumber = (minimized || isHidden) ? nil : (matchedNumber ?? lastKnownWindowNumbers[id])

        return WindowSnapshot(
            id: id,
            pid: id.pid,
            windowNumber: windowNumber,
            quartzFrame: resolvedFrame,
            isMinimized: minimized,
            isHidden: isHidden,
            isFocused: isFocused
        )
    }

    // MARK: - Workspace Notifications

    private func subscribeWorkspaceNotifications() {
        let center = NSWorkspace.shared.notificationCenter

        let activateToken = center.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let pid = (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
            MainActor.assumeIsolated {
                self?.handleApplicationActivated(pid: pid)
            }
        }

        let hideToken = center.addObserver(
            forName: NSWorkspace.didHideApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let pid = (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
            MainActor.assumeIsolated {
                if let pid, pid != self?.selfPID {
                    self?.onEvent?(.applicationHidden(pid))
                }
            }
        }

        let unhideToken = center.addObserver(
            forName: NSWorkspace.didUnhideApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let pid = (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
            MainActor.assumeIsolated {
                if let pid, pid != self?.selfPID {
                    self?.onEvent?(.applicationShown(pid))
                }
            }
        }

        let terminateToken = center.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let pid = (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
            MainActor.assumeIsolated {
                if let pid {
                    self?.handleApplicationTerminated(pid: pid)
                }
            }
        }

        let spaceToken = center.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.onEvent?(.activeSpaceChanged)
            }
        }

        workspaceObserverTokens = [
            activateToken,
            hideToken,
            unhideToken,
            terminateToken,
            spaceToken,
        ]
    }

    private func handleApplicationActivated(pid: pid_t?) {
        guard isTracking else { return }

        guard let pid else {
            onEvent?(.focusedWindowChanged(nil))
            return
        }

        if pid == selfPID {
            onEvent?(.focusedWindowChanged(nil))
            return
        }

        ensureObserver(for: pid)
        let runningApp = NSRunningApplication(processIdentifier: pid)
        let snapshot = runningApp.flatMap {
            focusedWindowSnapshot(for: $0, onScreenWindows: windowListProvider.onScreenLayerZeroWindows())
        }
        onEvent?(.focusedWindowChanged(snapshot))
    }

    private func handleApplicationTerminated(pid: pid_t) {
        if let observer = observers.removeValue(forKey: pid) {
            let source = AXObserverGetRunLoopSource(observer)
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }

        let matchingIDs = trackedElements.keys.filter { $0.pid == pid }
        for id in matchingIDs {
            trackedElements.removeValue(forKey: id)
            lastKnownFrames.removeValue(forKey: id)
            lastKnownWindowNumbers.removeValue(forKey: id)
        }

        if pid != selfPID {
            onEvent?(.applicationTerminated(pid))
        }
    }

    // MARK: - AXObserver Setup & Callback

    private func ensureObserver(for pid: pid_t) {
        guard pid != selfPID, observers[pid] == nil else {
            return
        }

        var observerRef: AXObserver?
        let createResult = AXObserverCreate(pid, axObserverCallback, &observerRef)
        guard createResult == .success, let observer = observerRef else {
            return
        }

        let appElement = AXUIElementCreateApplication(pid)
        let refcon = Unmanaged.passUnretained(self).toOpaque()

        var addedCount = 0
        for notification in Self.observedNotifications {
            let addResult = AXObserverAddNotification(observer, appElement, notification as CFString, refcon)
            if addResult == .success || addResult == .notificationAlreadyRegistered {
                addedCount += 1
            }
        }

        guard addedCount > 0 else {
            return
        }

        let source = AXObserverGetRunLoopSource(observer)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        observers[pid] = observer
    }

    fileprivate func handleAXNotification(
        element: AXUIElement,
        notificationName: String
    ) {
        guard isTracking else { return }

        var pid: pid_t = 0
        guard AXUIElementGetPid(element, &pid) == .success, pid != selfPID else {
            return
        }

        switch notificationName {
        case kAXFocusedWindowChangedNotification, kAXMainWindowChangedNotification:
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else {
                return
            }
            if let runningApp = NSRunningApplication(processIdentifier: pid) {
                let snapshot = focusedWindowSnapshot(
                    for: runningApp,
                    onScreenWindows: windowListProvider.onScreenLayerZeroWindows()
                )
                onEvent?(.focusedWindowChanged(snapshot))
            }

        case kAXWindowMovedNotification, kAXWindowResizedNotification:
            guard isWindowElement(element) else { return }
            if let snapshot = makeSnapshot(for: element, pid: pid) {
                onEvent?(.windowMovedOrResized(snapshot))
            }

        case kAXWindowMiniaturizedNotification:
            let id = makeWindowIdentifier(pid: pid, element: element)
            if trackedElements[id] != nil || isWindowElement(element) {
                trackedElements[id] = element
                onEvent?(.windowMinimized(id))
            }

        case kAXWindowDeminiaturizedNotification:
            guard isWindowElement(element) else { return }
            if let snapshot = makeSnapshot(for: element, pid: pid, forceUnminimized: true) {
                onEvent?(.windowDeminiaturized(snapshot))
            }

        case kAXUIElementDestroyedNotification:
            let id = makeWindowIdentifier(pid: pid, element: element)
            if let cached = trackedElements[id], CFEqual(cached, element) {
                trackedElements.removeValue(forKey: id)
                lastKnownFrames.removeValue(forKey: id)
                lastKnownWindowNumbers.removeValue(forKey: id)
                onEvent?(.windowClosed(id))
            }

        case kAXApplicationHiddenNotification:
            onEvent?(.applicationHidden(pid))

        case kAXApplicationShownNotification:
            onEvent?(.applicationShown(pid))

        default:
            break
        }
    }

    // MARK: - AX Element Helpers

    private func makeWindowIdentifier(pid: pid_t, element: AXUIElement) -> WindowIdentifier {
        WindowIdentifier(pid: pid, axElementHash: UInt(CFHash(element)))
    }

    private func focusedWindowSnapshot(
        for runningApp: NSRunningApplication,
        onScreenWindows: [OnScreenWindowInfo]
    ) -> WindowSnapshot? {
        let pid = runningApp.processIdentifier
        guard pid != selfPID else { return nil }

        let appElement = AXUIElementCreateApplication(pid)
        guard let windowElement = copyWindowElement(from: appElement) else {
            return nil
        }

        return makeSnapshot(
            for: windowElement,
            pid: pid,
            isHiddenOverride: runningApp.isHidden,
            isFocusedOverride: true,
            onScreenWindows: onScreenWindows
        )
    }

    private func makeSnapshot(
        for windowElement: AXUIElement,
        pid: pid_t,
        forceUnminimized: Bool = false,
        isHiddenOverride: Bool? = nil,
        isFocusedOverride: Bool? = nil,
        onScreenWindows: [OnScreenWindowInfo]? = nil
    ) -> WindowSnapshot? {
        guard let frame = copyWindowFrame(from: windowElement) else {
            return nil
        }

        let id = makeWindowIdentifier(pid: pid, element: windowElement)
        trackedElements[id] = windowElement
        lastKnownFrames[id] = frame

        let isMinimized = forceUnminimized
            ? false
            : (copyBoolAttribute(kAXMinimizedAttribute, from: windowElement) ?? false)

        let isHidden: Bool
        if let isHiddenOverride {
            isHidden = isHiddenOverride
        } else {
            isHidden = NSRunningApplication(processIdentifier: pid)?.isHidden ?? false
        }

        let isFocused: Bool
        if let isFocusedOverride {
            isFocused = isFocusedOverride
        } else if NSWorkspace.shared.frontmostApplication?.processIdentifier == pid {
            let appElement = AXUIElementCreateApplication(pid)
            if let focusedElement = copyWindowElement(from: appElement) {
                isFocused = CFEqual(focusedElement, windowElement)
            } else {
                isFocused = false
            }
        } else {
            isFocused = false
        }

        let resolvedOnScreen = onScreenWindows ?? windowListProvider.onScreenLayerZeroWindows()
        let matchedNumber = (isMinimized || isHidden)
            ? nil
            : OcclusionCalculator.matchWindowNumber(
                pid: pid,
                quartzFrame: frame,
                onScreenWindows: resolvedOnScreen
            )
        if let matchedNumber {
            lastKnownWindowNumbers[id] = matchedNumber
        }
        let windowNumber = (isMinimized || isHidden) ? nil : (matchedNumber ?? lastKnownWindowNumbers[id])

        return WindowSnapshot(
            id: id,
            pid: pid,
            windowNumber: windowNumber,
            quartzFrame: frame,
            isMinimized: isMinimized,
            isHidden: isHidden,
            isFocused: isFocused
        )
    }

    private func isWindowElement(_ element: AXUIElement) -> Bool {
        let id_pid: pid_t = {
            var p: pid_t = 0
            AXUIElementGetPid(element, &p)
            return p
        }()
        if id_pid != 0 {
            let id = makeWindowIdentifier(pid: id_pid, element: element)
            if let cached = trackedElements[id], CFEqual(cached, element) {
                return true
            }
        }
        return copyStringAttribute(kAXRoleAttribute, from: element) == kAXWindowRole
    }

    private func copyWindowElement(from appElement: AXUIElement) -> AXUIElement? {
        if let focused = copyAXUIElementAttribute(kAXFocusedWindowAttribute, from: appElement) {
            return focused
        }
        return copyAXUIElementAttribute(kAXMainWindowAttribute, from: appElement)
    }

    private func copyAXUIElementAttribute(_ attribute: String, from element: AXUIElement) -> AXUIElement? {
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        guard status == .success, let value, CFGetTypeID(value) == AXUIElementGetTypeID() else {
            return nil
        }
        return unsafeDowncast(value, to: AXUIElement.self)
    }

    private func copyWindowFrame(from element: AXUIElement) -> CGRect? {
        var positionValue: CFTypeRef?
        var sizeValue: CFTypeRef?

        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &positionValue) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeValue) == .success,
              let posRef = positionValue,
              let sizeRef = sizeValue,
              CFGetTypeID(posRef) == AXValueGetTypeID(),
              CFGetTypeID(sizeRef) == AXValueGetTypeID()
        else {
            return nil
        }

        let posAX = unsafeDowncast(posRef, to: AXValue.self)
        let sizeAX = unsafeDowncast(sizeRef, to: AXValue.self)

        var origin = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetType(posAX) == .cgPoint,
              AXValueGetType(sizeAX) == .cgSize,
              AXValueGetValue(posAX, .cgPoint, &origin),
              AXValueGetValue(sizeAX, .cgSize, &size),
              origin.x.isFinite,
              origin.y.isFinite,
              size.width.isFinite,
              size.height.isFinite,
              size.width > 0,
              size.height > 0
        else {
            return nil
        }

        return CGRect(origin: origin, size: size)
    }

    private func copyBoolAttribute(_ attribute: String, from element: AXUIElement) -> Bool? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              let boolValue = value as? Bool
        else {
            return nil
        }
        return boolValue
    }

    private func copyStringAttribute(_ attribute: String, from element: AXUIElement) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              let stringValue = value as? String
        else {
            return nil
        }
        return stringValue
    }
}

private let axObserverCallback: AXObserverCallback = { _, element, notification, refcon in
    guard let refcon else { return }
    let notificationName = notification as String
    nonisolated(unsafe) let axElement = element
    let tracker = Unmanaged<AccessibilityWindowTracker>.fromOpaque(refcon).takeUnretainedValue()
    MainActor.assumeIsolated {
        tracker.handleAXNotification(element: axElement, notificationName: notificationName)
    }
}
