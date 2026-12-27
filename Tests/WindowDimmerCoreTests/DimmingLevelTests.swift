import Testing
@testable import WindowDimmerCore

@Suite("DimmingLevelMath & Appearance Tests")
struct DimmingLevelTests {
    @Test("stepDownBrightness (⌃⌘-) increases opacity by 0.10 steps and clamps at 0.90")
    func stepDownBrightnessStepsAndClamps() {
        var opacity = 0.0
        let expectedSteps = [0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.7, 0.8, 0.9]

        for expected in expectedSteps {
            opacity = DimmingLevelMath.stepDownBrightness(from: opacity)
            #expect(opacity == expected)
        }

        // Subsequent steps remain clamped at maxOpacity (0.90)
        for _ in 0..<3 {
            opacity = DimmingLevelMath.stepDownBrightness(from: opacity)
            #expect(opacity == DimmingConfiguration.maxOpacity)
        }
    }

    @Test("stepUpBrightness (⌃⌘+) decreases opacity by 0.10 steps and clamps at 0.0")
    func stepUpBrightnessStepsAndClamps() {
        var opacity = DimmingConfiguration.maxOpacity
        let expectedSteps = [0.8, 0.7, 0.6, 0.5, 0.4, 0.3, 0.2, 0.1, 0.0]

        for expected in expectedSteps {
            opacity = DimmingLevelMath.stepUpBrightness(from: opacity)
            #expect(opacity == expected)
        }

        // Subsequent steps remain clamped at minOpacity (0.0)
        for _ in 0..<3 {
            opacity = DimmingLevelMath.stepUpBrightness(from: opacity)
            #expect(opacity == 0.0)
        }
    }

    @Test("clamp handles NaN, +/-infinity, negative values, and floating-point noise")
    func clampEdgeCases() {
        #expect(DimmingLevelMath.clamp(.nan) == 0.0)
        #expect(DimmingLevelMath.clamp(.nan, min: 0.2, max: 0.8) == 0.2)
        #expect(DimmingLevelMath.clamp(.infinity) == DimmingConfiguration.maxOpacity)
        #expect(DimmingLevelMath.clamp(-.infinity) == 0.0)
        #expect(DimmingLevelMath.clamp(-0.5) == 0.0)
        #expect(DimmingLevelMath.clamp(-0.0) == 0.0)
        #expect(DimmingLevelMath.clamp(1.0) == 0.9)

        // Floating-point accumulation noise like 0.1 + 0.2 == 0.30000000000000004
        #expect(DimmingLevelMath.clamp(0.1 + 0.2) == 0.3)
        #expect(DimmingLevelMath.clamp(0.7 - 0.1) == 0.6)
    }

    @Test("stepDownBrightness and stepUpBrightness handle non-finite current and custom config")
    func stepNonFiniteAndCustomConfig() {
        let custom = DimmingConfiguration(step: 0.25, minOpacity: 0.1, maxOpacity: 0.75)

        #expect(DimmingLevelMath.stepDownBrightness(from: 0.1, config: custom) == 0.35)
        #expect(DimmingLevelMath.stepDownBrightness(from: 0.6, config: custom) == 0.75)
        #expect(DimmingLevelMath.stepUpBrightness(from: 0.2, config: custom) == 0.1)

        #expect(DimmingLevelMath.stepDownBrightness(from: .nan) == 0.0)
        #expect(DimmingLevelMath.stepDownBrightness(from: .infinity) == 0.9)
        #expect(DimmingLevelMath.stepUpBrightness(from: -.infinity) == 0.0)
    }

    @Test("clampWarmth handles bounds and non-finite inputs")
    func clampWarmthBehavior() {
        #expect(DimmingLevelMath.clampWarmth(-1.0) == 0.0)
        #expect(DimmingLevelMath.clampWarmth(-0.0) == 0.0)
        #expect(DimmingLevelMath.clampWarmth(0.0) == 0.0)
        #expect(DimmingLevelMath.clampWarmth(0.5) == 0.5)
        #expect(DimmingLevelMath.clampWarmth(1.0) == 1.0)
        #expect(DimmingLevelMath.clampWarmth(2.5) == 1.0)
        #expect(DimmingLevelMath.clampWarmth(.nan) == 0.0)
        #expect(DimmingLevelMath.clampWarmth(-.infinity) == 0.0)
        #expect(DimmingLevelMath.clampWarmth(.infinity) == 1.0)
    }

    @Test("tintColorComponents interpolates from neutral black to warm amber-black")
    func tintColorInterpolation() {
        let neutral = DimmingLevelMath.tintColorComponents(warmth: 0.0, opacity: 0.4)
        #expect(neutral == DimmingColorComponents(red: 0.0, green: 0.0, blue: 0.0, alpha: 0.4))

        let halfWarm = DimmingLevelMath.tintColorComponents(warmth: 0.5, opacity: 0.6)
        #expect(abs(halfWarm.red - 0.12) < 1e-9)
        #expect(abs(halfWarm.green - 0.055) < 1e-9)
        #expect(halfWarm.blue == 0.0)
        #expect(halfWarm.alpha == 0.6)

        let fullWarm = DimmingLevelMath.tintColorComponents(warmth: 1.5, opacity: 1.2)
        #expect(abs(fullWarm.red - 0.24) < 1e-9)
        #expect(abs(fullWarm.green - 0.11) < 1e-9)
        #expect(fullWarm.blue == 0.0)
        #expect(fullWarm.alpha == DimmingConfiguration.maxOpacity)

        let appearance = DimmingAppearance(opacity: 0.5, warmth: 1.0)
        #expect(appearance.colorComponents == DimmingColorComponents(red: 0.24, green: 0.11, blue: 0.0, alpha: 0.5))
    }
}
