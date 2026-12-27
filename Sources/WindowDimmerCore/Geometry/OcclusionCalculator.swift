import CoreGraphics
import Darwin

public enum OcclusionCalculator: Sendable {
    private static let defaultMatchTolerance: CGFloat = 4.0

    /// Computes overlay-local occlusion rectangles (in Cocoa/CALayer local bounds of the overlay,
    /// where (0,0) is bottom-left of the overlay window) representing portions covered by layer-0
    /// windows positioned in front of `targetWindow` in `onScreenWindows`.
    public static func occludingLocalRects(
        targetQuartzFrame: CGRect,
        targetWindowNumber: CGWindowID?,
        targetPID: pid_t,
        selfPID: pid_t,
        onScreenWindows: [OnScreenWindowInfo],
        primaryScreenHeight: CGFloat
    ) -> [CGRect] {
        _ = primaryScreenHeight
        guard isValidTargetFrame(targetQuartzFrame) else {
            return []
        }

        var localRects: [CGRect] = []

        for entry in onScreenWindows {
            guard isEligibleLayerZeroWindow(entry) else {
                continue
            }
            if entry.ownerPID == selfPID {
                continue
            }

            if let targetWindowNumber {
                if entry.windowNumber == targetWindowNumber {
                    break
                }
            } else if entry.ownerPID == targetPID,
                      framesMatch(entry.quartzBounds, targetQuartzFrame, tolerance: defaultMatchTolerance) {
                break
            }

            let inter = entry.quartzBounds.intersection(targetQuartzFrame)
            if !inter.isNull,
               inter.width.isFinite,
               inter.height.isFinite,
               inter.width > 0,
               inter.height > 0 {
                let localRect = CGRect(
                    x: inter.minX - targetQuartzFrame.minX,
                    y: targetQuartzFrame.maxY - inter.maxY,
                    width: inter.width,
                    height: inter.height
                )
                localRects.append(localRect)
            }
        }

        return localRects
    }

    /// Computes unclipped overlay-local frames (in Cocoa local coordinates of the overlay)
    /// for layer-0 windows strictly in front of the target that intersect `targetQuartzFrame`.
    /// Preserving the full unclipped bounds lets the renderer punch rounded-corner cutouts
    /// matching the front window's actual corners without falsely rounding clipped edges.
    public static func occludingUnclippedLocalFrames(
        targetQuartzFrame: CGRect,
        targetWindowNumber: CGWindowID?,
        targetPID: pid_t,
        selfPID: pid_t,
        onScreenWindows: [OnScreenWindowInfo]
    ) -> [CGRect] {
        guard isValidTargetFrame(targetQuartzFrame) else {
            return []
        }

        var localFrames: [CGRect] = []

        for entry in onScreenWindows {
            guard isEligibleLayerZeroWindow(entry) else {
                continue
            }
            if entry.ownerPID == selfPID {
                continue
            }

            if let targetWindowNumber {
                if entry.windowNumber == targetWindowNumber {
                    break
                }
            } else if entry.ownerPID == targetPID,
                      framesMatch(entry.quartzBounds, targetQuartzFrame, tolerance: defaultMatchTolerance) {
                break
            }

            let inter = entry.quartzBounds.intersection(targetQuartzFrame)
            if !inter.isNull,
               inter.width.isFinite,
               inter.height.isFinite,
               inter.width > 0,
               inter.height > 0 {
                let fullLocal = CGRect(
                    x: entry.quartzBounds.minX - targetQuartzFrame.minX,
                    y: targetQuartzFrame.maxY - entry.quartzBounds.maxY,
                    width: entry.quartzBounds.width,
                    height: entry.quartzBounds.height
                )
                localFrames.append(fullLocal)
            }
        }

        return localFrames
    }

    /// Best-effort match between an AX window (pid + quartzFrame) and `CGWindowListCopyWindowInfo` entries.
    public static func matchWindowNumber(
        pid: pid_t,
        quartzFrame: CGRect,
        onScreenWindows: [OnScreenWindowInfo],
        tolerance: CGFloat = 4.0
    ) -> CGWindowID? {
        guard isValidTargetFrame(quartzFrame),
              tolerance.isFinite,
              tolerance >= 0
        else {
            return nil
        }

        var bestWindowNumber: CGWindowID?
        var bestDelta: CGFloat = .infinity

        for entry in onScreenWindows {
            guard isEligibleLayerZeroWindow(entry),
                  entry.ownerPID == pid,
                  framesMatch(entry.quartzBounds, quartzFrame, tolerance: tolerance)
            else {
                continue
            }

            let delta = frameDelta(entry.quartzBounds, quartzFrame)
            if delta < bestDelta {
                bestDelta = delta
                bestWindowNumber = entry.windowNumber
                if delta == 0 {
                    break
                }
            }
        }

        return bestWindowNumber
    }

    /// Finds the matching on-screen layer-0 window entry by `windowNumber` (preferred)
    /// or fallback `pid` + `quartzFrame` match.
    public static func matchingOnScreenWindow(
        windowNumber: CGWindowID?,
        pid: pid_t,
        quartzFrame: CGRect,
        onScreenWindows: [OnScreenWindowInfo],
        tolerance: CGFloat = 4.0
    ) -> OnScreenWindowInfo? {
        if let windowNumber {
            return onScreenWindows.first {
                isEligibleLayerZeroWindow($0) && $0.windowNumber == windowNumber
            }
        }
        guard let matchedID = matchWindowNumber(
            pid: pid,
            quartzFrame: quartzFrame,
            onScreenWindows: onScreenWindows,
            tolerance: tolerance
        ) else {
            return nil
        }
        return onScreenWindows.first {
            isEligibleLayerZeroWindow($0) && $0.windowNumber == matchedID
        }
    }

    /// Returns true if an on-screen window's width and height match the expected AX window size
    /// within tolerance.
    public static func isSizeConsistent(
        onScreenBounds: CGRect,
        expectedQuartzFrame: CGRect,
        tolerance: CGFloat = 16.0
    ) -> Bool {
        guard isValidTargetFrame(expectedQuartzFrame), isValidTargetFrame(onScreenBounds) else {
            return false
        }
        return abs(onScreenBounds.width - expectedQuartzFrame.width) <= tolerance
            && abs(onScreenBounds.height - expectedQuartzFrame.height) <= tolerance
    }

    /// Returns true when `onScreenBounds` looks like a Stage Manager strip or Mission Control
    /// scaled-down thumbnail (both width and height shrunk substantially below the AX window size).
    /// This avoids false hides during fast interactive window drags or normal single-edge resizing.
    public static func isLikelyShrunkThumbnail(
        onScreenBounds: CGRect,
        expectedQuartzFrame: CGRect
    ) -> Bool {
        guard isValidTargetFrame(expectedQuartzFrame), isValidTargetFrame(onScreenBounds) else {
            return false
        }
        return onScreenBounds.width <= expectedQuartzFrame.width * 0.65
            && onScreenBounds.height <= expectedQuartzFrame.height * 0.65
            && (expectedQuartzFrame.width - onScreenBounds.width) > 40.0
            && (expectedQuartzFrame.height - onScreenBounds.height) > 40.0
    }

    /// Returns true if `overlayWindowNumber` is already stacked directly above `targetWindowNumber`
    /// in the front-to-back `onScreenWindows` list (with no other eligible layer-0 window between them).
    public static func isOrderedDirectlyAbove(
        overlayWindowNumber: CGWindowID,
        targetWindowNumber: CGWindowID,
        onScreenWindows: [OnScreenWindowInfo]
    ) -> Bool {
        var overlayIdx: Int?
        var targetIdx: Int?
        for (idx, entry) in onScreenWindows.enumerated() {
            if entry.windowNumber == overlayWindowNumber {
                overlayIdx = idx
            } else if entry.windowNumber == targetWindowNumber {
                targetIdx = idx
                break
            }
        }
        guard let oIdx = overlayIdx, let tIdx = targetIdx, oIdx < tIdx else {
            return false
        }
        // Ensure no other eligible layer-0 window sits between the overlay and the target
        for idx in (oIdx + 1)..<tIdx {
            if isEligibleLayerZeroWindow(onScreenWindows[idx]) {
                return false
            }
        }
        return true
    }

    /// Returns true if `targetWindowNumber` is the frontmost eligible layer-0 external window
    /// (no other non-self eligible layer-0 window appears before it in `onScreenWindows`).
    public static func isFrontmostExternalWindow(
        targetWindowNumber: CGWindowID,
        selfPID: pid_t,
        onScreenWindows: [OnScreenWindowInfo]
    ) -> Bool {
        for entry in onScreenWindows {
            guard isEligibleLayerZeroWindow(entry), entry.ownerPID != selfPID else {
                continue
            }
            return entry.windowNumber == targetWindowNumber
        }
        return false
    }

    /// Returns true if any eligible layer-0 external window in front of the target overlaps
    /// the target frame expanded by `margin` points. When false, the overlay can stay safely
    /// at layer 1 without occluding any other window and without flickering on click.
    public static func hasNearbyFrontExternalWindow(
        targetQuartzFrame: CGRect,
        targetWindowNumber: CGWindowID,
        selfPID: pid_t,
        onScreenWindows: [OnScreenWindowInfo],
        margin: CGFloat = 24.0
    ) -> Bool {
        guard isValidTargetFrame(targetQuartzFrame) else {
            return false
        }
        let expandedTarget = targetQuartzFrame.insetBy(dx: -margin, dy: -margin)
        for entry in onScreenWindows {
            guard isEligibleLayerZeroWindow(entry), entry.ownerPID != selfPID else {
                continue
            }
            if entry.windowNumber == targetWindowNumber {
                return false
            }
            if entry.quartzBounds.intersects(expandedTarget) {
                return true
            }
        }
        return false
    }

    /// Returns the windowNumber of the frontmost eligible layer-0 external window containing `quartzPoint`.
    public static func frontmostExternalWindowNumber(
        atQuartzPoint quartzPoint: CGPoint,
        selfPID: pid_t,
        onScreenWindows: [OnScreenWindowInfo]
    ) -> CGWindowID? {
        for entry in onScreenWindows {
            guard isEligibleLayerZeroWindow(entry), entry.ownerPID != selfPID else {
                continue
            }
            if entry.quartzBounds.contains(quartzPoint) {
                return entry.windowNumber
            }
        }
        return nil
    }

    /// Returns true if the target window appears in the current on-screen layer-0 window list
    /// at a geometry consistent with its active AX frame (filtering out Stage Manager / Mission Control
    /// shrunk thumbnails that keep the same CGWindowID while scaled down into the side strip).
    public static func isWindowOnScreen(
        windowNumber: CGWindowID?,
        pid: pid_t,
        quartzFrame: CGRect,
        onScreenWindows: [OnScreenWindowInfo],
        tolerance: CGFloat = 4.0
    ) -> Bool {
        if let windowNumber {
            guard let entry = onScreenWindows.first(where: {
                isEligibleLayerZeroWindow($0) && $0.windowNumber == windowNumber
            }) else {
                return false
            }
            return isGeometryConsistentWithActiveWindow(
                onScreenBounds: entry.quartzBounds,
                expectedQuartzFrame: quartzFrame,
                tolerance: max(tolerance, 16.0)
            )
        }

        return matchWindowNumber(
            pid: pid,
            quartzFrame: quartzFrame,
            onScreenWindows: onScreenWindows,
            tolerance: tolerance
        ) != nil
    }

    private static func isGeometryConsistentWithActiveWindow(
        onScreenBounds: CGRect,
        expectedQuartzFrame: CGRect,
        tolerance: CGFloat
    ) -> Bool {
        guard isValidTargetFrame(expectedQuartzFrame) else {
            return true
        }
        // Only reject size divergence (e.g., Stage Manager / Mission Control shrunk thumbnails).
        // Do NOT reject origin divergence here, because fast window drags can temporarily move
        // CGWindowBounds > 50pt ahead of the last AX notification; rejecting origin would hide
        // and flash the overlay mid-drag.
        return isSizeConsistent(
            onScreenBounds: onScreenBounds,
            expectedQuartzFrame: expectedQuartzFrame,
            tolerance: tolerance
        )
    }

    private static func isEligibleLayerZeroWindow(_ info: OnScreenWindowInfo) -> Bool {
        info.layer == 0
            && info.alpha.isFinite
            && info.alpha > 0.01
            && !info.quartzBounds.isNull
            && info.quartzBounds.origin.x.isFinite
            && info.quartzBounds.origin.y.isFinite
            && info.quartzBounds.size.width.isFinite
            && info.quartzBounds.size.height.isFinite
            && info.quartzBounds.size.width >= 2.0
            && info.quartzBounds.size.height >= 2.0
    }

    private static func isValidTargetFrame(_ frame: CGRect) -> Bool {
        !frame.isNull
            && frame.origin.x.isFinite
            && frame.origin.y.isFinite
            && frame.size.width.isFinite
            && frame.size.height.isFinite
            && frame.size.width > 0
            && frame.size.height > 0
    }

    private static func framesMatch(_ lhs: CGRect, _ rhs: CGRect, tolerance: CGFloat) -> Bool {
        abs(lhs.minX - rhs.minX) <= tolerance
            && abs(lhs.minY - rhs.minY) <= tolerance
            && abs(lhs.width - rhs.width) <= tolerance
            && abs(lhs.height - rhs.height) <= tolerance
    }

    private static func frameDelta(_ lhs: CGRect, _ rhs: CGRect) -> CGFloat {
        abs(lhs.minX - rhs.minX)
            + abs(lhs.minY - rhs.minY)
            + abs(lhs.width - rhs.width)
            + abs(lhs.height - rhs.height)
    }
}
