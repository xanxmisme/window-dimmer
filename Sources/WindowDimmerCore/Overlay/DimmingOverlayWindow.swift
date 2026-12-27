import AppKit
import QuartzCore
import SwiftUI

@MainActor
public struct OverlayWindowDescriptor: Sendable, Equatable {
    public static let expectedLevel: NSWindow.Level = .floating
    public static let expectedCollectionBehavior: NSWindow.CollectionBehavior = [
        .canJoinAllSpaces,
        .transient,
        .ignoresCycle,
        .fullScreenAuxiliary,
    ]

    public init() {}
}

@MainActor
public final class DimmingOverlayContentView: NSView {
    public private(set) var dimmingAppearance: DimmingAppearance = DimmingAppearance()
    public private(set) var occlusionLocalRects: [CGRect] = []
    public private(set) var occlusionCutoutFrames: [CGRect] = []

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.isOpaque = false
        layer?.backgroundColor = NSColor.clear.cgColor
        layer?.cornerCurve = .continuous
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    public override var isFlipped: Bool { false }
    public override var isOpaque: Bool { false }

    public override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    public func configure(
        appearance: DimmingAppearance,
        occlusionLocalRects: [CGRect],
        occlusionCutoutFrames: [CGRect] = []
    ) {
        guard self.dimmingAppearance != appearance
                || self.occlusionLocalRects != occlusionLocalRects
                || self.occlusionCutoutFrames != occlusionCutoutFrames else {
            return
        }
        self.dimmingAppearance = appearance
        self.occlusionLocalRects = occlusionLocalRects
        self.occlusionCutoutFrames = occlusionCutoutFrames

        let hasOcclusion = !occlusionLocalRects.isEmpty || !occlusionCutoutFrames.isEmpty

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if !hasOcclusion {
            // Pure GPU-composited solid tint layer: zero CPU redraws and zero resize flicker
            layer?.contents = nil
            let c = appearance.colorComponents
            if c.alpha > 0 {
                layer?.backgroundColor = CGColor(
                    srgbRed: CGFloat(c.red),
                    green: CGFloat(c.green),
                    blue: CGFloat(c.blue),
                    alpha: CGFloat(c.alpha)
                )
            } else {
                layer?.backgroundColor = NSColor.clear.cgColor
            }
            let r = appearance.cornerRadius.isFinite ? max(0.0, appearance.cornerRadius) : 0.0
            layer?.cornerRadius = CGFloat(r)
            layer?.cornerCurve = .continuous
            layer?.masksToBounds = r > 0
            needsDisplay = false
        } else {
            layer?.backgroundColor = NSColor.clear.cgColor
            layer?.cornerRadius = 0
            layer?.masksToBounds = false
            needsDisplay = true
            displayIfNeeded()
        }
        CATransaction.commit()
    }

    private static func continuousRoundedRectPath(in rect: CGRect, radius: CGFloat) -> CGPath {
        let clampedRadius = min(max(0.0, radius), rect.width * 0.5, rect.height * 0.5)
        guard clampedRadius > 0 else {
            return CGPath(rect: rect, transform: nil)
        }
        return RoundedRectangle(cornerRadius: clampedRadius, style: .continuous)
            .path(in: rect)
            .cgPath
    }

    public override func draw(_ dirtyRect: NSRect) {
        guard let cgContext = NSGraphicsContext.current?.cgContext else {
            return
        }

        // When using pure CALayer compositing for on-screen solid tint (no occlusion cutouts),
        // avoid double-blending over layer.backgroundColor unless rendering offscreen (e.g., tests).
        let hasOcclusion = !occlusionLocalRects.isEmpty || !occlusionCutoutFrames.isEmpty
        if !hasOcclusion, NSGraphicsContext.current?.isDrawingToScreen == true {
            cgContext.clear(bounds)
            return
        }

        cgContext.clear(bounds)

        let components = dimmingAppearance.colorComponents
        guard components.alpha > 0,
              bounds.width > 0,
              bounds.height > 0
        else {
            return
        }

        cgContext.saveGState()
        defer { cgContext.restoreGState() }

        let requestedRadius = dimmingAppearance.cornerRadius.isFinite ? max(0.0, dimmingAppearance.cornerRadius) : 0.0
        let effectiveRadius = min(CGFloat(requestedRadius), bounds.width * 0.5, bounds.height * 0.5)
        if effectiveRadius > 0 {
            let clipPath = Self.continuousRoundedRectPath(in: bounds, radius: effectiveRadius)
            cgContext.addPath(clipPath)
            cgContext.clip()
        }

        let fillColor = CGColor(
            srgbRed: CGFloat(components.red),
            green: CGFloat(components.green),
            blue: CGFloat(components.blue),
            alpha: CGFloat(components.alpha)
        )
        cgContext.setFillColor(fillColor)
        cgContext.fill(bounds)

        if !occlusionCutoutFrames.isEmpty {
            cgContext.setBlendMode(.clear)
            for fullRect in occlusionCutoutFrames {
                guard !fullRect.isNull,
                      fullRect.origin.x.isFinite,
                      fullRect.origin.y.isFinite,
                      fullRect.size.width.isFinite,
                      fullRect.size.height.isFinite,
                      fullRect.size.width > 0,
                      fullRect.size.height > 0
                else {
                    continue
                }
                let cutoutRadius = min(CGFloat(requestedRadius), fullRect.width * 0.5, fullRect.height * 0.5)
                if cutoutRadius > 0 {
                    let cutoutPath = Self.continuousRoundedRectPath(in: fullRect, radius: cutoutRadius)
                    cgContext.addPath(cutoutPath)
                    cgContext.fillPath()
                } else {
                    cgContext.fill(fullRect)
                }
            }
        } else {
            for rect in occlusionLocalRects {
                guard !rect.isNull,
                      rect.origin.x.isFinite,
                      rect.origin.y.isFinite,
                      rect.size.width.isFinite,
                      rect.size.height.isFinite,
                      rect.size.width > 0,
                      rect.size.height > 0
                else {
                    continue
                }
                let intersection = rect.intersection(bounds)
                if !intersection.isNull, intersection.width > 0, intersection.height > 0 {
                    cgContext.clear(intersection)
                }
            }
        }
    }
}

@MainActor
public final class DimmingOverlayWindow: NSPanel, OverlayWindowControlling {
    public private(set) var currentOpacity: Double = 0.0
    public private(set) var currentWarmth: Double = 0.0
    public private(set) var currentOcclusionRects: [CGRect] = []

    public let overlayContentView: DimmingOverlayContentView

    public override var canBecomeKey: Bool { false }
    public override var canBecomeMain: Bool { false }

    public var currentFrame: CGRect {
        frame
    }

    public var overlayWindowNumber: CGWindowID? {
        windowNumber > 0 ? CGWindowID(windowNumber) : nil
    }

    public convenience init() {
        self.init(contentRect: .zero)
    }

    public init(contentRect: CGRect) {
        let initialSize = CGSize(
            width: contentRect.width.isFinite && contentRect.width > 0 ? contentRect.width : 1.0,
            height: contentRect.height.isFinite && contentRect.height > 0 ? contentRect.height : 1.0
        )
        let normalizedRect = CGRect(
            origin: CGPoint(
                x: contentRect.origin.x.isFinite ? contentRect.origin.x : 0.0,
                y: contentRect.origin.y.isFinite ? contentRect.origin.y : 0.0
            ),
            size: initialSize
        )
        let view = DimmingOverlayContentView(frame: CGRect(origin: .zero, size: initialSize))
        self.overlayContentView = view

        super.init(
            contentRect: normalizedRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        ignoresMouseEvents = true
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = OverlayWindowDescriptor.expectedLevel
        collectionBehavior = OverlayWindowDescriptor.expectedCollectionBehavior
        hidesOnDeactivate = false
        isMovable = false
        animationBehavior = .none
        isExcludedFromWindowsMenu = true
        isReleasedWhenClosed = false
        contentView = view
    }

    private static let frontmostOverlayLevel = NSWindow.Level(rawValue: NSWindow.Level.normal.rawValue + 1)

    public func update(
        cocoaFrame: CGRect,
        appearance: DimmingAppearance,
        occlusionLocalRects: [CGRect]
    ) {
        update(
            cocoaFrame: cocoaFrame,
            appearance: appearance,
            occlusionLocalRects: occlusionLocalRects,
            occlusionCutoutFrames: [],
            relativeToWindowNumber: nil,
            isFrontmost: false,
            needsReorder: true
        )
    }

    public func update(
        cocoaFrame: CGRect,
        appearance: DimmingAppearance,
        occlusionLocalRects: [CGRect],
        occlusionCutoutFrames: [CGRect],
        relativeToWindowNumber: CGWindowID?,
        isFrontmost: Bool,
        needsReorder: Bool
    ) {
        guard !cocoaFrame.isNull,
              cocoaFrame.origin.x.isFinite,
              cocoaFrame.origin.y.isFinite,
              cocoaFrame.size.width.isFinite,
              cocoaFrame.size.height.isFinite,
              cocoaFrame.size.width > 0,
              cocoaFrame.size.height > 0
        else {
            hide()
            return
        }

        let clampedOpacity = DimmingLevelMath.clamp(appearance.opacity)
        let clampedWarmth = DimmingLevelMath.clampWarmth(appearance.warmth)
        let cornerRadius = appearance.cornerRadius.isFinite ? max(0.0, appearance.cornerRadius) : 0.0
        let normalizedAppearance = DimmingAppearance(
            opacity: clampedOpacity,
            warmth: clampedWarmth,
            cornerRadius: cornerRadius
        )

        let useManagedLayer = relativeToWindowNumber != nil

        currentOpacity = normalizedAppearance.opacity
        currentWarmth = normalizedAppearance.warmth
        currentOcclusionRects = occlusionLocalRects

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        // Keep managed overlays consistently at layer 1 (normal + 1) and never toggle between
        // layer 0 and layer 1. That guarantees no layer-0 window can ever jump above the overlay
        // on click or drag (eliminating click/drag flicker completely), while rounded occlusion
        // cutouts cleanly mask out any overlapping front windows at 120Hz.
        let desiredLevel: NSWindow.Level = useManagedLayer
            ? Self.frontmostOverlayLevel
            : OverlayWindowDescriptor.expectedLevel

        let levelChanged = level != desiredLevel
        if levelChanged {
            level = desiredLevel
        }

        let sizeChanged = frame.size != cocoaFrame.size
        if frame != cocoaFrame {
            if !sizeChanged {
                setFrameOrigin(cocoaFrame.origin)
            } else {
                setFrame(cocoaFrame, display: false)
            }
        }
        if sizeChanged || overlayContentView.frame.size != cocoaFrame.size {
            overlayContentView.frame = CGRect(origin: .zero, size: cocoaFrame.size)
            if !occlusionLocalRects.isEmpty || !occlusionCutoutFrames.isEmpty {
                overlayContentView.needsDisplay = true
            }
        }
        overlayContentView.configure(
            appearance: normalizedAppearance,
            occlusionLocalRects: occlusionLocalRects,
            occlusionCutoutFrames: occlusionCutoutFrames
        )

        if !isVisible || levelChanged {
            orderFrontRegardless()
        }

        CATransaction.commit()
    }

    public func hide() {
        orderOut(nil)
    }

    public override func close() {
        orderOut(nil)
        super.close()
    }
}
