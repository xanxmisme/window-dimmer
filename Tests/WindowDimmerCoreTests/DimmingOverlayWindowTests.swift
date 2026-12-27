import AppKit
import Testing
@testable import WindowDimmerCore

@Suite("DimmingOverlayWindow & ContentView Tests")
@MainActor
struct DimmingOverlayWindowTests {
    private func ensureAppKitInitialized() {
        _ = NSApplication.shared
    }

    @Test("DimmingOverlayWindow enforces click-through, non-activating, floating multi-space attributes")
    func windowAttributes() {
        ensureAppKitInitialized()
        let window = DimmingOverlayWindow(contentRect: CGRect(x: 100, y: 100, width: 400, height: 300))
        defer { window.close() }

        #expect(window.ignoresMouseEvents == true)
        #expect(window.canBecomeKey == false)
        #expect(window.canBecomeMain == false)
        #expect(window.isOpaque == false)
        #expect(window.hasShadow == false)
        #expect(window.hidesOnDeactivate == false)
        #expect(window.isMovable == false)
        #expect(window.level == .floating)
        #expect(window.level == OverlayWindowDescriptor.expectedLevel)
        #expect(window.collectionBehavior.contains(.canJoinAllSpaces))
        #expect(window.collectionBehavior.contains(.transient))
        #expect(window.collectionBehavior.contains(.ignoresCycle))
        #expect(window.collectionBehavior.contains(.fullScreenAuxiliary))
        #expect(window.overlayContentView.isOpaque == false)
        #expect(window.overlayContentView.isFlipped == false)
        #expect(window.overlayContentView.hitTest(NSPoint(x: 20, y: 20)) == nil)
    }

    @Test("update, hide, and close transition visibility, frame, appearance, and occlusion rects")
    func lifecycleTransitions() {
        ensureAppKitInitialized()
        let window = DimmingOverlayWindow()
        defer { window.close() }

        let targetFrame = CGRect(x: 150, y: 220, width: 640, height: 480)
        let occlusionRects = [
            CGRect(x: 20, y: 30, width: 200, height: 150),
            CGRect(x: 120, y: 80, width: 200, height: 150),
        ]
        let appearance = DimmingAppearance(opacity: 0.45, warmth: 0.6, cornerRadius: 12.0)

        window.update(cocoaFrame: targetFrame, appearance: appearance, occlusionLocalRects: occlusionRects)

        #expect(window.isVisible == true)
        #expect(window.currentFrame == targetFrame)
        #expect(window.currentOpacity == 0.45)
        #expect(window.currentWarmth == 0.6)
        #expect(window.currentOcclusionRects == occlusionRects)
        #expect(window.overlayContentView.dimmingAppearance == appearance)
        #expect(window.overlayContentView.occlusionLocalRects == occlusionRects)
        #expect(window.overlayContentView.frame.size == targetFrame.size)

        window.hide()
        #expect(window.isVisible == false)

        // Invalid frame hides safely
        window.update(cocoaFrame: targetFrame, appearance: appearance, occlusionLocalRects: [])
        #expect(window.isVisible == true)
        window.update(cocoaFrame: .zero, appearance: appearance, occlusionLocalRects: [])
        #expect(window.isVisible == false)

        window.close()
        #expect(window.isVisible == false)
    }

    @Test("DimmingOverlayContentView draw clears overlapping occlusion rects without XOR parity artifacts")
    func drawClearsOverlappingOcclusionRects() throws {
        ensureAppKitInitialized()
        let bounds = CGRect(x: 0, y: 0, width: 200, height: 200)
        let window = DimmingOverlayWindow(contentRect: bounds)
        defer { window.close() }

        let overlappingRects = [
            CGRect(x: 40, y: 40, width: 80, height: 80),
            CGRect(x: 80, y: 80, width: 80, height: 80),
        ]
        window.update(
            cocoaFrame: CGRect(x: 50, y: 50, width: 200, height: 200),
            appearance: DimmingAppearance(opacity: 0.5, warmth: 0.8, cornerRadius: 0.0),
            occlusionLocalRects: overlappingRects
        )

        let view = window.overlayContentView
        let bitmap = try #require(
            NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: 200,
                pixelsHigh: 200,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            )
        )

        // Render directly into the offscreen bitmap context
        let context = try #require(NSGraphicsContext(bitmapImageRep: bitmap))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        view.draw(view.bounds)
        context.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()

        // Also exercise AppKit's cacheDisplay path safely
        if let cachedRep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: cachedRep)
        }

        // Pixel (10, 10) is inside the dimmed area and outside both occlusion rects -> non-zero alpha
        let dimmedColor = try #require(bitmap.colorAt(x: 10, y: 10))
        #expect(dimmedColor.alphaComponent > 0.35)

        // Note: bitmap.colorAt(x:y:) uses top-left pixel coordinates; since y=100 is vertically symmetric in [0, 200]:
        // Local rect 1 covers x:[40,120], y:[40,120] -> top-left y:[80,160]
        // Local rect 2 covers x:[80,160], y:[80,160] -> top-left y:[40,120]
        // Overlap region: x:[80,120], cocoa y:[80,120] -> bitmap y:[80,120]
        let singleOcclusionColor = try #require(bitmap.colorAt(x: 50, y: 140))
        #expect(singleOcclusionColor.alphaComponent == 0.0)

        let overlapOcclusionColor = try #require(bitmap.colorAt(x: 100, y: 100))
        #expect(overlapOcclusionColor.alphaComponent == 0.0)
    }

    @Test("Unclipped occlusionCutoutFrames punch rounded corners matching front window curvature")
    func roundedOcclusionCutoutPreservesCornerOutsideRadius() throws {
        ensureAppKitInitialized()
        let bounds = CGRect(x: 0, y: 0, width: 200, height: 200)
        let window = DimmingOverlayWindow(contentRect: bounds)
        defer { window.close() }

        // Front window covers right half starting at x=100, y=50..250 (bottom-left corner sits at (100, 50) inside bounds)
        let frontFullLocal = CGRect(x: 100, y: 50, width: 160, height: 200)
        window.update(
            cocoaFrame: CGRect(x: 50, y: 50, width: 200, height: 200),
            appearance: DimmingAppearance(opacity: 0.6, warmth: 0.0, cornerRadius: 20.0),
            occlusionLocalRects: [frontFullLocal.intersection(bounds)],
            occlusionCutoutFrames: [frontFullLocal],
            relativeToWindowNumber: nil,
            isFrontmost: false,
            needsReorder: false
        )

        let view = window.overlayContentView
        let bitmap = try #require(
            NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: 200,
                pixelsHigh: 200,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            )
        )

        let context = try #require(NSGraphicsContext(bitmapImageRep: bitmap))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        view.draw(view.bounds)
        context.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()

        // Interior of front window (x=150, cocoa y=120 -> bitmap y=80) must be fully cleared
        let insideFront = try #require(bitmap.colorAt(x: 150, y: 80))
        #expect(insideFront.alphaComponent == 0.0)

        // Exact square corner (x=101, cocoa y=51 -> bitmap y=149) sits outside the 20pt rounded arc,
        // so it must STILL be dimmed (not cut out as a sharp square!)
        let outsideRoundedCorner = try #require(bitmap.colorAt(x: 101, y: 149))
        #expect(outsideRoundedCorner.alphaComponent > 0.4)
    }
}
