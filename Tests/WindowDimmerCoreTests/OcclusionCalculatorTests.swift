import CoreGraphics
import Testing
@testable import WindowDimmerCore

@Suite("OcclusionCalculator Tests")
struct OcclusionCalculatorTests {
    private let selfPID: pid_t = 9999
    private let targetPID: pid_t = 100
    private let targetWindowNumber: CGWindowID = 42
    private let primaryHeight: CGFloat = 1000.0

    @Test("Computes local Cocoa occlusion rects only for eligible layer-0 windows strictly in front of target")
    func frontToBackAndFiltering() {
        let targetFrame = CGRect(x: 100, y: 100, width: 400, height: 300) // Quartz: Y in [100, 400]

        let onScreen: [OnScreenWindowInfo] = [
            // Self-PID overlay window in front -> must be ignored
            OnScreenWindowInfo(windowNumber: 1, ownerPID: selfPID, layer: 0, alpha: 0.5, quartzBounds: targetFrame),
            // Non-layer-0 system/menu window in front -> must be ignored
            OnScreenWindowInfo(windowNumber: 2, ownerPID: 200, layer: 25, alpha: 1.0, quartzBounds: targetFrame),
            // Invisible helper window (alpha <= 0.01) -> must be ignored
            OnScreenWindowInfo(windowNumber: 3, ownerPID: 201, layer: 0, alpha: 0.01, quartzBounds: targetFrame),
            // Tiny (< 2pt) helper window -> must be ignored
            OnScreenWindowInfo(windowNumber: 4, ownerPID: 202, layer: 0, alpha: 1.0, quartzBounds: CGRect(x: 150, y: 150, width: 1.5, height: 200)),
            // Front window 1: partially overlaps top-left of target in Quartz (x: [50, 220], y: [80, 200])
            // Intersection in Quartz: x [100, 220], y [100, 200] -> width 120, height 100
            // Local Cocoa (origin bottom-left of target): x = 100 - 100 = 0, y = 400 - 200 = 200
            OnScreenWindowInfo(windowNumber: 10, ownerPID: 300, layer: 0, alpha: 1.0, quartzBounds: CGRect(x: 50, y: 80, width: 170, height: 120)),
            // Front window 2: disjoint from target -> no rect emitted
            OnScreenWindowInfo(windowNumber: 11, ownerPID: 301, layer: 0, alpha: 1.0, quartzBounds: CGRect(x: 600, y: 600, width: 200, height: 200)),
            // Target window itself
            OnScreenWindowInfo(windowNumber: targetWindowNumber, ownerPID: targetPID, layer: 0, alpha: 1.0, quartzBounds: targetFrame),
            // Window behind target -> must NOT occlude target
            OnScreenWindowInfo(windowNumber: 20, ownerPID: 400, layer: 0, alpha: 1.0, quartzBounds: targetFrame),
        ]

        let rects = OcclusionCalculator.occludingLocalRects(
            targetQuartzFrame: targetFrame,
            targetWindowNumber: targetWindowNumber,
            targetPID: targetPID,
            selfPID: selfPID,
            onScreenWindows: onScreen,
            primaryScreenHeight: primaryHeight
        )

        #expect(rects == [CGRect(x: 0, y: 200, width: 120, height: 100)])
    }

    @Test("Full overlap produces full local bounds rect and fallback matching works without windowNumber")
    func fullOverlapAndFallbackMatch() {
        let targetFrame = CGRect(x: 200, y: 300, width: 500, height: 400)
        let coveringFrame = CGRect(x: 150, y: 250, width: 700, height: 600)

        let onScreen: [OnScreenWindowInfo] = [
            OnScreenWindowInfo(windowNumber: 50, ownerPID: 500, layer: 0, alpha: 1.0, quartzBounds: coveringFrame),
            // Slight 2pt AX-vs-CG frame difference, matched by fallback PID + tolerance
            OnScreenWindowInfo(windowNumber: 77, ownerPID: targetPID, layer: 0, alpha: 1.0, quartzBounds: CGRect(x: 201, y: 301, width: 499, height: 400)),
            // Behind target
            OnScreenWindowInfo(windowNumber: 88, ownerPID: 600, layer: 0, alpha: 1.0, quartzBounds: targetFrame),
        ]

        let rects = OcclusionCalculator.occludingLocalRects(
            targetQuartzFrame: targetFrame,
            targetWindowNumber: nil,
            targetPID: targetPID,
            selfPID: selfPID,
            onScreenWindows: onScreen,
            primaryScreenHeight: primaryHeight
        )

        #expect(rects == [CGRect(x: 0, y: 0, width: 500, height: 400)])
    }

    @Test("matchWindowNumber picks closest match within tolerance and ignores ineligible entries")
    func matchWindowNumberBehavior() {
        let targetFrame = CGRect(x: 100, y: 100, width: 400, height: 300)
        let onScreen: [OnScreenWindowInfo] = [
            // Ineligible: layer != 0
            OnScreenWindowInfo(windowNumber: 1, ownerPID: targetPID, layer: 3, alpha: 1.0, quartzBounds: targetFrame),
            // Ineligible: alpha <= 0.01
            OnScreenWindowInfo(windowNumber: 2, ownerPID: targetPID, layer: 0, alpha: 0.0, quartzBounds: targetFrame),
            // Outside tolerance (delta 5pt)
            OnScreenWindowInfo(windowNumber: 3, ownerPID: targetPID, layer: 0, alpha: 1.0, quartzBounds: CGRect(x: 105, y: 100, width: 400, height: 300)),
            // Within tolerance (delta 3pt)
            OnScreenWindowInfo(windowNumber: 4, ownerPID: targetPID, layer: 0, alpha: 1.0, quartzBounds: CGRect(x: 103, y: 100, width: 400, height: 300)),
            // Closer within tolerance (delta 1pt)
            OnScreenWindowInfo(windowNumber: 5, ownerPID: targetPID, layer: 0, alpha: 1.0, quartzBounds: CGRect(x: 101, y: 100, width: 400, height: 300)),
            // Different PID exact frame -> ignored
            OnScreenWindowInfo(windowNumber: 6, ownerPID: targetPID + 1, layer: 0, alpha: 1.0, quartzBounds: targetFrame),
        ]

        let matched = OcclusionCalculator.matchWindowNumber(
            pid: targetPID,
            quartzFrame: targetFrame,
            onScreenWindows: onScreen,
            tolerance: 4.0
        )
        #expect(matched == 5)
    }

    @Test("isWindowOnScreen detects presence by windowNumber or fallback frame match")
    func isWindowOnScreenChecks() {
        let targetFrame = CGRect(x: 100, y: 100, width: 400, height: 300)
        let invisibleOnly = [
            OnScreenWindowInfo(windowNumber: targetWindowNumber, ownerPID: targetPID, layer: 0, alpha: 0.005, quartzBounds: targetFrame),
        ]
        #expect(
            OcclusionCalculator.isWindowOnScreen(
                windowNumber: targetWindowNumber,
                pid: targetPID,
                quartzFrame: targetFrame,
                onScreenWindows: invisibleOnly
            ) == false
        )

        let visibleList = [
            OnScreenWindowInfo(windowNumber: targetWindowNumber, ownerPID: targetPID, layer: 0, alpha: 1.0, quartzBounds: targetFrame),
        ]
        #expect(
            OcclusionCalculator.isWindowOnScreen(
                windowNumber: targetWindowNumber,
                pid: targetPID,
                quartzFrame: targetFrame,
                onScreenWindows: visibleList
            ) == true
        )
        #expect(
            OcclusionCalculator.isWindowOnScreen(
                windowNumber: nil,
                pid: targetPID,
                quartzFrame: targetFrame,
                onScreenWindows: visibleList
            ) == true
        )
        #expect(
            OcclusionCalculator.isWindowOnScreen(
                windowNumber: 999,
                pid: targetPID,
                quartzFrame: targetFrame,
                onScreenWindows: visibleList
            ) == false
        )
    }
}
