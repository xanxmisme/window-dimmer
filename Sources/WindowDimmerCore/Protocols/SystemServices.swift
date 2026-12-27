import CoreGraphics
import Darwin

@MainActor
public protocol PermissionChecking: AnyObject {
    func isAccessibilityTrusted(prompt: Bool) -> Bool
    func openAccessibilitySettings()
}

@MainActor
public protocol OverlayWindowControlling: AnyObject {
    var isVisible: Bool { get }
    var currentFrame: CGRect { get }
    var currentOpacity: Double { get }
    var currentWarmth: Double { get }
    var currentOcclusionRects: [CGRect] { get }
    var ignoresMouseEvents: Bool { get }
    var overlayWindowNumber: CGWindowID? { get }

    func update(
        cocoaFrame: CGRect,
        appearance: DimmingAppearance,
        occlusionLocalRects: [CGRect]
    )
    func update(
        cocoaFrame: CGRect,
        appearance: DimmingAppearance,
        occlusionLocalRects: [CGRect],
        occlusionCutoutFrames: [CGRect],
        relativeToWindowNumber: CGWindowID?,
        isFrontmost: Bool,
        needsReorder: Bool
    )
    func hide()
    func close()
}

public extension OverlayWindowControlling {
    var overlayWindowNumber: CGWindowID? { nil }

    func update(
        cocoaFrame: CGRect,
        appearance: DimmingAppearance,
        occlusionLocalRects: [CGRect],
        occlusionCutoutFrames: [CGRect],
        relativeToWindowNumber: CGWindowID?,
        isFrontmost: Bool,
        needsReorder: Bool
    ) {
        update(
            cocoaFrame: cocoaFrame,
            appearance: appearance,
            occlusionLocalRects: occlusionLocalRects
        )
    }
}

@MainActor
public protocol OverlayWindowFactory: AnyObject {
    func makeOverlayWindow() -> any OverlayWindowControlling
}

public enum WindowEvent: Sendable, Equatable {
    case focusedWindowChanged(WindowSnapshot?)
    case windowMovedOrResized(WindowSnapshot)
    case windowMinimized(WindowIdentifier)
    case windowDeminiaturized(WindowSnapshot)
    case windowClosed(WindowIdentifier)
    case applicationHidden(pid_t)
    case applicationShown(pid_t)
    case applicationTerminated(pid_t)
    case activeSpaceChanged
}

@MainActor
public protocol AccessibilityWindowTracking: AnyObject {
    var onEvent: (@MainActor (WindowEvent) -> Void)? { get set }
    func startTracking()
    func stopTracking()
    func currentFocusedExternalWindow() -> WindowSnapshot?
    func refreshWindow(_ id: WindowIdentifier) -> WindowSnapshot?
}

@MainActor
public protocol WindowListProviding: AnyObject {
    var selfPID: pid_t { get }
    var primaryScreenHeight: CGFloat { get }
    func onScreenLayerZeroWindows() -> [OnScreenWindowInfo]
    func windowBounds(for windowNumber: CGWindowID) -> CGRect?
}

public extension WindowListProviding {
    func windowBounds(for windowNumber: CGWindowID) -> CGRect? {
        onScreenLayerZeroWindows().first { $0.windowNumber == windowNumber }?.quartzBounds
    }
}

@MainActor
public protocol HotKeyRegistering: AnyObject {
    var onHotKey: (@MainActor (HotKeyAction) -> Void)? { get set }
    @discardableResult
    func registerDefaults() -> Bool
    func unregisterAll()
}
