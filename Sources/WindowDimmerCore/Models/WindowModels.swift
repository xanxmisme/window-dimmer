import CoreGraphics
import Darwin

/// Stable identity for an external window across its entire lifecycle (move, resize, minimize, close),
/// independent of transient `CGWindowID` matching.
public struct WindowIdentifier: Sendable, Hashable {
    public let pid: pid_t
    public let axElementHash: UInt

    public init(pid: pid_t, axElementHash: UInt) {
        self.pid = pid
        self.axElementHash = axElementHash
    }
}

/// Snapshot of an observed external window in Quartz global top-left coordinates.
public struct WindowSnapshot: Sendable, Equatable {
    public let id: WindowIdentifier
    public let pid: pid_t
    /// Transient matched CGWindowID from CGWindowList (nil if unmatched/minimized); used for occlusion matching, not identity equality.
    public let windowNumber: CGWindowID?
    /// Window frame in Quartz global coordinates (top-left of primary display is (0,0), Y down).
    public let quartzFrame: CGRect
    public let isMinimized: Bool
    public let isHidden: Bool
    public let isFocused: Bool

    public init(
        id: WindowIdentifier,
        pid: pid_t,
        windowNumber: CGWindowID? = nil,
        quartzFrame: CGRect,
        isMinimized: Bool = false,
        isHidden: Bool = false,
        isFocused: Bool = false
    ) {
        self.id = id
        self.pid = pid
        self.windowNumber = windowNumber
        self.quartzFrame = quartzFrame
        self.isMinimized = isMinimized
        self.isHidden = isHidden
        self.isFocused = isFocused
    }
}

/// Entry from CGWindowListCopyWindowInfo (visible layer 0 on-screen windows, ordered front-to-back).
public struct OnScreenWindowInfo: Sendable, Equatable {
    public let windowNumber: CGWindowID
    public let ownerPID: pid_t
    public let layer: Int
    public let alpha: Double
    /// Frame in Quartz global top-left coordinates.
    public let quartzBounds: CGRect

    public init(
        windowNumber: CGWindowID,
        ownerPID: pid_t,
        layer: Int,
        alpha: Double = 1.0,
        quartzBounds: CGRect
    ) {
        self.windowNumber = windowNumber
        self.ownerPID = ownerPID
        self.layer = layer
        self.alpha = alpha
        self.quartzBounds = quartzBounds
    }
}

public struct TrackedWindowState: Sendable, Equatable {
    public var snapshot: WindowSnapshot
    public var opacity: Double
    /// Saved non-zero opacity for optional toggle-dimming shortcut restore.
    public var lastNonZeroOpacity: Double?

    public init(
        snapshot: WindowSnapshot,
        opacity: Double = 0.0,
        lastNonZeroOpacity: Double? = nil
    ) {
        self.snapshot = snapshot
        self.opacity = opacity
        self.lastNonZeroOpacity = lastNonZeroOpacity
    }
}
