import CoreGraphics

public enum CoordinateConverter: Sendable {
    /// Converts a rectangle in Quartz global coordinates (origin top-left of primary display, Y down)
    /// to Cocoa screen coordinates (origin bottom-left of primary display, Y up).
    /// - Parameters:
    ///   - quartzRect: Rectangle in Quartz/AX global points.
    ///   - primaryScreenHeight: Height in points of the primary display (`CGDisplayBounds(CGMainDisplayID()).height`,
    ///     equivalently the `NSScreen` whose `frame.origin == .zero`).
    /// - Returns: Converted `CGRect`, or `nil` if `quartzRect` has non-finite values or non-positive width/height,
    ///   or `primaryScreenHeight <= 0` / non-finite.
    public static func quartzToCocoa(
        _ quartzRect: CGRect,
        primaryScreenHeight: CGFloat
    ) -> CGRect? {
        guard isValidRect(quartzRect),
              primaryScreenHeight.isFinite,
              primaryScreenHeight > 0
        else {
            return nil
        }

        let cocoaY = primaryScreenHeight - quartzRect.origin.y - quartzRect.size.height
        guard cocoaY.isFinite else {
            return nil
        }

        return CGRect(
            x: quartzRect.origin.x,
            y: cocoaY,
            width: quartzRect.size.width,
            height: quartzRect.size.height
        )
    }

    /// Inverse conversion from Cocoa screen coordinates to Quartz global coordinates.
    public static func cocoaToQuartz(
        _ cocoaRect: CGRect,
        primaryScreenHeight: CGFloat
    ) -> CGRect? {
        guard isValidRect(cocoaRect),
              primaryScreenHeight.isFinite,
              primaryScreenHeight > 0
        else {
            return nil
        }

        let quartzY = primaryScreenHeight - cocoaRect.origin.y - cocoaRect.size.height
        guard quartzY.isFinite else {
            return nil
        }

        return CGRect(
            x: cocoaRect.origin.x,
            y: quartzY,
            width: cocoaRect.size.width,
            height: cocoaRect.size.height
        )
    }

    private static func isValidRect(_ rect: CGRect) -> Bool {
        !rect.isNull
            && rect.origin.x.isFinite
            && rect.origin.y.isFinite
            && rect.size.width.isFinite
            && rect.size.height.isFinite
            && rect.size.width > 0
            && rect.size.height > 0
    }
}
