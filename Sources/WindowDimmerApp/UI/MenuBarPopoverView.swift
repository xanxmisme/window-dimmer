import AppKit
import SwiftUI
import WindowDimmerCore

@MainActor
public struct MenuBarPopoverView: View {
    @ObservedObject private var controller: DimmerController

    public init(controller: DimmerController) {
        self.controller = controller
    }

    private var opacityBinding: Binding<Double> {
        Binding(
            get: { controller.activeDimmingOpacity },
            set: { controller.setActiveWindowOpacity($0) }
        )
    }

    private var warmthBinding: Binding<Double> {
        Binding(
            get: { controller.warmth },
            set: { controller.setWarmth($0) }
        )
    }

    private var cornerRadiusBinding: Binding<Double> {
        Binding(
            get: { controller.cornerRadius },
            set: { controller.setCornerRadius($0) }
        )
    }

    private var isDimmingControlEnabled: Bool {
        controller.isAccessibilityTrusted && controller.activeTargetWindow != nil
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            headerSection

            if !controller.isAccessibilityTrusted {
                accessibilityBanner
            }

            Divider()

            targetAndDimmingSection

            warmthSection

            cornerRadiusSection

            actionButtonsSection

            Divider()

            footerSection
        }
        .padding(14)
        .frame(width: 292)
    }

    private var headerSection: some View {
        HStack(spacing: 8) {
            Image(systemName: "sun.min.fill")
                .foregroundStyle(.secondary)
            Text("Window Dimmer")
                .font(.headline)
            Spacer()
            if controller.dimmedWindowCount > 0 {
                Text("\(controller.dimmedWindowCount) dimmed")
                    .font(.caption.weight(.medium))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color.accentColor.opacity(0.18)))
                    .foregroundStyle(Color.accentColor)
            }
        }
    }

    private var accessibilityBanner: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text("Accessibility Access Required")
                    .font(.subheadline.weight(.semibold))
            }
            Text("Grant Accessibility permission to track and dim external windows.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Grant Access") {
                controller.requestAccessibilityPermission()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(Color.orange.opacity(0.12))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color.orange.opacity(0.35), lineWidth: 1)
        )
    }

    private var targetAndDimmingSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Circle()
                    .fill(controller.activeTargetWindow != nil ? Color.green : Color.secondary.opacity(0.4))
                    .frame(width: 7, height: 7)
                Text(controller.activeTargetWindow != nil ? "Focused Window" : "No active external window")
                    .font(.subheadline)
                    .foregroundStyle(controller.activeTargetWindow != nil ? .primary : .secondary)
                Spacer()
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Dimming")
                        .font(.subheadline.weight(.medium))
                    Spacer()
                    Text("\(Int((controller.activeDimmingOpacity * 100).rounded()))%")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                Slider(
                    value: opacityBinding,
                    in: 0.0...controller.configuration.maxOpacity
                )
                .disabled(!isDimmingControlEnabled)
            }
        }
    }

    private var warmthSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Warm Tint")
                    .font(.subheadline.weight(.medium))
                Spacer()
                Text("\(Int((controller.warmth * 100).rounded()))%")
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            Slider(
                value: warmthBinding,
                in: 0.0...1.0
            )
        }
    }

    private var cornerRadiusSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Corner Radius")
                    .font(.subheadline.weight(.medium))
                Spacer()
                Text("\(Int(controller.cornerRadius.rounded())) pt")
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            Slider(
                value: cornerRadiusBinding,
                in: 0.0...28.0,
                step: 1.0
            )
        }
    }

    private var actionButtonsSection: some View {
        HStack(spacing: 8) {
            Button("Clear Active") {
                controller.clearActiveWindow()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(controller.activeDimmingOpacity <= 0)

            Button("Clear All") {
                controller.clearAllWindows()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(controller.dimmedWindowCount == 0)

            Spacer()
        }
    }

    private var footerSection: some View {
        HStack(alignment: .center) {
            Text("⌃⌘- Dim • ⌃⌘+ Brighten • ⌃⌘0 Toggle")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
            Spacer()
            Button("Quit") {
                NSApplication.shared.terminate(nil)
            }
            .buttonStyle(.borderless)
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)
        }
    }
}
