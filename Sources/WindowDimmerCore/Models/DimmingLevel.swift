import Foundation

public struct DimmingConfiguration: Sendable, Equatable, Hashable {
    public static let defaultStep: Double = 0.10
    public static let minOpacity: Double = 0.0
    public static let maxOpacity: Double = 0.90 // Never 1.0 so user never locks themselves out of seeing a window

    public var step: Double
    public var minOpacity: Double
    public var maxOpacity: Double

    public init(
        step: Double = DimmingConfiguration.defaultStep,
        minOpacity: Double = DimmingConfiguration.minOpacity,
        maxOpacity: Double = DimmingConfiguration.maxOpacity
    ) {
        self.step = step
        self.minOpacity = minOpacity
        self.maxOpacity = maxOpacity
    }
}

public struct DimmingAppearance: Sendable, Equatable, Hashable {
    /// Dimming opacity in [0.0, maxOpacity]. 0.0 = undimmed (no visible overlay).
    public var opacity: Double
    /// Optional warm color-temperature tint in [0.0, 1.0]. 0.0 = neutral black, >0 = warm amber-black tint.
    public var warmth: Double
    /// Corner radius in points for matching macOS window corners (default 10.0).
    public var cornerRadius: Double

    public init(opacity: Double = 0.0, warmth: Double = 0.0, cornerRadius: Double = 10.0) {
        self.opacity = opacity
        self.warmth = warmth
        self.cornerRadius = cornerRadius
    }

    public var colorComponents: DimmingColorComponents {
        DimmingLevelMath.tintColorComponents(warmth: warmth, opacity: opacity)
    }
}

public struct DimmingColorComponents: Sendable, Equatable, Hashable {
    public let red: Double
    public let green: Double
    public let blue: Double
    public let alpha: Double

    public init(red: Double, green: Double, blue: Double, alpha: Double) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }
}

public enum DimmingLevelMath: Sendable {
    public static func clamp(
        _ value: Double,
        min: Double = 0.0,
        max: Double = DimmingConfiguration.maxOpacity
    ) -> Double {
        let lower = min.isFinite ? min : 0.0
        let upper = max.isFinite ? Swift.max(lower, max) : Swift.max(lower, DimmingConfiguration.maxOpacity)

        if value.isNaN {
            return lower == 0.0 ? 0.0 : lower
        }
        if value == .infinity {
            return upper == 0.0 ? 0.0 : upper
        }
        if value == -.infinity {
            return lower == 0.0 ? 0.0 : lower
        }

        let bounded = Swift.min(Swift.max(value, lower), upper)
        let rounded = (bounded * 1000.0).rounded() / 1000.0
        let result = Swift.min(Swift.max(rounded, lower), upper)
        return result == 0.0 ? 0.0 : result
    }

    /// Increases dimming opacity because Control + Command + - lowers brightness / dims further.
    public static func stepDownBrightness(
        from current: Double,
        config: DimmingConfiguration = DimmingConfiguration()
    ) -> Double {
        let step = config.step.isFinite ? Swift.max(0.0, config.step) : DimmingConfiguration.defaultStep
        return clamp(current + step, min: config.minOpacity, max: config.maxOpacity)
    }

    /// Decreases dimming opacity because Control + Command + + raises brightness / lightens.
    public static func stepUpBrightness(
        from current: Double,
        config: DimmingConfiguration = DimmingConfiguration()
    ) -> Double {
        let step = config.step.isFinite ? Swift.max(0.0, config.step) : DimmingConfiguration.defaultStep
        return clamp(current - step, min: config.minOpacity, max: config.maxOpacity)
    }

    public static func clampWarmth(_ value: Double) -> Double {
        if value.isNaN || value == -.infinity {
            return 0.0
        }
        if value == .infinity {
            return 1.0
        }
        let clamped = Swift.min(Swift.max(value, 0.0), 1.0)
        return clamped == 0.0 ? 0.0 : clamped
    }

    public static func tintColorComponents(
        warmth: Double,
        opacity: Double,
        maxOpacity: Double = DimmingConfiguration.maxOpacity
    ) -> DimmingColorComponents {
        let w = clampWarmth(warmth)
        let a = clamp(opacity, min: 0.0, max: maxOpacity)
        return DimmingColorComponents(
            red: 0.24 * w,
            green: 0.11 * w,
            blue: 0.0,
            alpha: a
        )
    }
}
