import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import WindowDimmerCore

@MainActor
public final class CGWindowListService: WindowListProviding {
    public let selfPID: pid_t

    public init(selfPID: pid_t = ProcessInfo.processInfo.processIdentifier) {
        self.selfPID = selfPID
    }

    public var primaryScreenHeight: CGFloat {
        if let primary = NSScreen.screens.first(where: { $0.frame.origin == .zero }) {
            return primary.frame.height
        }
        return CGDisplayBounds(CGMainDisplayID()).height
    }

    private static let ignoredSystemOwners: Set<String> = [
        "WindowManager",
        "Window Server",
        "Dock",
    ]

    public func onScreenLayerZeroWindows() -> [OnScreenWindowInfo] {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let rawList = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return []
        }

        var result: [OnScreenWindowInfo] = []
        result.reserveCapacity(rawList.count)

        for dict in rawList {
            if let ownerName = dict[kCGWindowOwnerName as String] as? String,
               Self.ignoredSystemOwners.contains(ownerName) {
                continue
            }
            guard let windowNumber = (dict[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  let ownerPID = (dict[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  let layer = (dict[kCGWindowLayer as String] as? NSNumber)?.intValue,
                  layer == 0,
                  let alpha = (dict[kCGWindowAlpha as String] as? NSNumber)?.doubleValue,
                  alpha.isFinite,
                  alpha > 0.01,
                  let boundsDict = dict[kCGWindowBounds as String] as? [String: Any],
                  let bounds = CGRect(dictionaryRepresentation: boundsDict as CFDictionary),
                  !bounds.isNull,
                  bounds.origin.x.isFinite,
                  bounds.origin.y.isFinite,
                  bounds.size.width.isFinite,
                  bounds.size.height.isFinite,
                  bounds.size.width >= 2.0,
                  bounds.size.height >= 2.0
            else {
                continue
            }

            result.append(
                OnScreenWindowInfo(
                    windowNumber: CGWindowID(windowNumber),
                    ownerPID: pid_t(ownerPID),
                    layer: layer,
                    alpha: alpha,
                    quartzBounds: bounds
                )
            )
        }

        return result
    }

    public func windowBounds(for windowNumber: CGWindowID) -> CGRect? {
        guard let rawList = CGWindowListCopyWindowInfo([.optionIncludingWindow], windowNumber) as? [[String: Any]],
              let dict = rawList.first,
              let boundsDict = dict[kCGWindowBounds as String] as? [String: Any],
              let bounds = CGRect(dictionaryRepresentation: boundsDict as CFDictionary),
              !bounds.isNull,
              bounds.origin.x.isFinite,
              bounds.origin.y.isFinite,
              bounds.size.width.isFinite,
              bounds.size.height.isFinite,
              bounds.size.width >= 2.0,
              bounds.size.height >= 2.0
        else {
            return nil
        }
        return bounds
    }
}

@MainActor
public final class AccessibilityPermissionChecker: PermissionChecking {
    private static let trustedCheckPromptKey = "AXTrustedCheckOptionPrompt"

    public init() {}

    public func isAccessibilityTrusted(prompt: Bool) -> Bool {
        if prompt {
            let options = [Self.trustedCheckPromptKey: true] as CFDictionary
            return AXIsProcessTrustedWithOptions(options)
        }
        return AXIsProcessTrusted()
    }

    public func openAccessibilitySettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") else {
            return
        }
        NSWorkspace.shared.open(url)
    }
}

@MainActor
public final class AppKitOverlayWindowFactory: OverlayWindowFactory {
    public init() {}

    public func makeOverlayWindow() -> any OverlayWindowControlling {
        DimmingOverlayWindow()
    }
}
