import CoreGraphics
import Testing
@testable import WindowDimmerCore

@Suite("CoordinateConverter Tests")
struct CoordinateConverterTests {
    private let primaryHeight: CGFloat = 1117.0
    private let primaryWidth: CGFloat = 1728.0

    @Test("Primary display Quartz <-> Cocoa conversion")
    func primaryDisplayConversion() throws {
        // Window at top-left (100, 50) in Quartz with size 800x600
        let quartzRect = CGRect(x: 100, y: 50, width: 800, height: 600)
        let cocoaRect = try #require(
            CoordinateConverter.quartzToCocoa(quartzRect, primaryScreenHeight: primaryHeight)
        )

        #expect(cocoaRect == CGRect(x: 100, y: 1117 - 50 - 600, width: 800, height: 600))

        let backToQuartz = try #require(
            CoordinateConverter.cocoaToQuartz(cocoaRect, primaryScreenHeight: primaryHeight)
        )
        #expect(backToQuartz == quartzRect)
    }

    @Test("Multi-display conversion uses primaryScreenHeight across all monitor arrangements")
    func multiDisplayArrangements() throws {
        let cases: [(name: String, quartz: CGRect, expectedCocoa: CGRect)] = [
            (
                "Secondary display above primary (y < 0)",
                CGRect(x: 200, y: -900, width: 1000, height: 700),
                CGRect(x: 200, y: 1117 - (-900) - 700, width: 1000, height: 700)
            ),
            (
                "Secondary display below primary (y >= primaryHeight)",
                CGRect(x: 50, y: 1200, width: 640, height: 480),
                CGRect(x: 50, y: 1117 - 1200 - 480, width: 640, height: 480)
            ),
            (
                "Secondary display left of primary (x < 0)",
                CGRect(x: -1440, y: 120, width: 1200, height: 800),
                CGRect(x: -1440, y: 1117 - 120 - 800, width: 1200, height: 800)
            ),
            (
                "Secondary display right of primary (x >= primaryWidth)",
                CGRect(x: primaryWidth + 100, y: 200, width: 900, height: 600),
                CGRect(x: primaryWidth + 100, y: 1117 - 200 - 600, width: 900, height: 600)
            ),
        ]

        for entry in cases {
            let cocoa = try #require(
                CoordinateConverter.quartzToCocoa(entry.quartz, primaryScreenHeight: primaryHeight),
                "\(entry.name) failed quartzToCocoa"
            )
            #expect(cocoa == entry.expectedCocoa, "\(entry.name) mismatch")

            let roundTrip = try #require(
                CoordinateConverter.cocoaToQuartz(cocoa, primaryScreenHeight: primaryHeight),
                "\(entry.name) failed cocoaToQuartz"
            )
            #expect(roundTrip == entry.quartz, "\(entry.name) round-trip mismatch")
        }
    }

    @Test("Invalid, degenerate, and non-finite inputs return nil")
    func invalidInputsReturnNil() {
        let validRect = CGRect(x: 10, y: 20, width: 300, height: 200)

        #expect(CoordinateConverter.quartzToCocoa(.null, primaryScreenHeight: primaryHeight) == nil)
        #expect(CoordinateConverter.cocoaToQuartz(.null, primaryScreenHeight: primaryHeight) == nil)
        #expect(CoordinateConverter.quartzToCocoa(.zero, primaryScreenHeight: primaryHeight) == nil)
        #expect(CoordinateConverter.cocoaToQuartz(.zero, primaryScreenHeight: primaryHeight) == nil)
        #expect(CoordinateConverter.quartzToCocoa(CGRect(x: 0, y: 0, width: 100, height: 0), primaryScreenHeight: primaryHeight) == nil)
        #expect(CoordinateConverter.quartzToCocoa(CGRect(x: 0, y: 0, width: -10, height: 100), primaryScreenHeight: primaryHeight) == nil)

        let nonFiniteRects = [
            CGRect(x: CGFloat.nan, y: 0, width: 100, height: 100),
            CGRect(x: 0, y: CGFloat.infinity, width: 100, height: 100),
            CGRect(x: 0, y: 0, width: CGFloat.nan, height: 100),
            CGRect(x: 0, y: 0, width: 100, height: CGFloat.infinity),
        ]
        for rect in nonFiniteRects {
            #expect(CoordinateConverter.quartzToCocoa(rect, primaryScreenHeight: primaryHeight) == nil)
            #expect(CoordinateConverter.cocoaToQuartz(rect, primaryScreenHeight: primaryHeight) == nil)
        }

        for badHeight in [CGFloat(0), -100, .nan, .infinity, -.infinity] {
            #expect(CoordinateConverter.quartzToCocoa(validRect, primaryScreenHeight: badHeight) == nil)
            #expect(CoordinateConverter.cocoaToQuartz(validRect, primaryScreenHeight: badHeight) == nil)
        }
    }
}
