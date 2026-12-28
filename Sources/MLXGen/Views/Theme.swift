import AppKit
import SwiftUI

/// Central design tokens for Anime Generator. Every adaptive color, spacing step, radius and type role lives
/// here so surfaces stay consistent in light and dark mode. Direction: warm paper and graphite with one
/// indigo signal; artwork leads and controls stay quiet.
enum Theme {
    // MARK: Color tokens (adaptive, contrast-checked for both appearances)

    /// Recessed stage behind the artwork.
    static let canvas = adaptive(light: 0xE3DFD7, dark: 0x0E0E10)
    /// Panels: sidebar, inspector, prompt dock, floating windows.
    static let surface = adaptive(light: 0xF5F3EE, dark: 0x17171A)
    /// Raised controls: text wells, chips, toolbars, thumbnails before they load.
    static let raised = adaptive(light: 0xFCFBF8, dark: 0x212125)
    /// Sunken wells: gallery strip, placeholders, progress readouts.
    static let sunken = adaptive(light: 0xEBE7DF, dark: 0x121214)
    /// Subtle hover fill.
    static let hover = adaptive(light: 0xE5E1D9, dark: 0x26262B)
    /// Hairline rules between sections and panels.
    static let rule = adaptive(light: 0xD8D3C8, dark: 0x2E2E34)
    /// Stronger rule for hovered or focused outlines.
    static let ruleStrong = adaptive(light: 0xB8B2A5, dark: 0x46464F)
    /// Input and field boundaries: at least 3:1 against raised and surface wells.
    static let controlRule = adaptive(light: 0x857E70, dark: 0x70707D)

    static let ink = adaptive(light: 0x1B1A17, dark: 0xF0EEE9)
    static let inkSecondary = adaptive(light: 0x54514A, dark: 0xAAA79F)
    static let inkTertiary = adaptive(light: 0x6C685E, dark: 0x8C8982)

    /// Primary signal: fills, selection, focus rings. Dark value keeps 3:1 on raised surfaces and 4.5:1 with white text.
    static let accent = adaptive(light: 0x2F4DA8, dark: 0x4C6ED6)
    /// Accent text and links on panel surfaces.
    static let accentText = adaptive(light: 0x2F4DA8, dark: 0x9DB5FF)
    /// Text and glyphs placed on an accent fill.
    static let accentInk = Color.white
    /// Quiet accent tint for selected rows and chips.
    static let accentWash = adaptive(light: 0xE3E8F6, dark: 0x1D2745)
    /// Outline for accent-tinted chips.
    static let accentRule = adaptive(light: 0xB5C2E8, dark: 0x33457C)

    static let success = adaptive(light: 0x1C6B3A, dark: 0x72D69A)
    static let warning = adaptive(light: 0x8A5A00, dark: 0xF0B45A)
    static let warningWash = adaptive(light: 0xF6EBD5, dark: 0x2E2515)
    static let warningRule = adaptive(light: 0xE4C98F, dark: 0x5C4520)
    static let danger = adaptive(light: 0xB02A20, dark: 0xFF8A80)
    static let dangerWash = adaptive(light: 0xF8E4E1, dark: 0x331A18)
    static let dangerRule = adaptive(light: 0xE7B4AD, dark: 0x6B322D)

    /// Keyboard focus outline.
    static let focus = accent
    static let shadow = Color.black.opacity(0.22)

    // MARK: Spacing scale (4, 8, 12 rhythm for dense workspace chrome)

    enum Space {
        static let x1: CGFloat = 2
        static let x2: CGFloat = 4
        static let x3: CGFloat = 6
        static let x4: CGFloat = 8
        static let x5: CGFloat = 10
        static let x6: CGFloat = 12
        static let x8: CGFloat = 16
        static let x10: CGFloat = 20
        static let x12: CGFloat = 24
        static let x16: CGFloat = 32
    }

    // MARK: Radii (concentric: inner = outer - padding)

    enum Radius {
        static let xs: CGFloat = 4
        static let sm: CGFloat = 6
        static let md: CGFloat = 8
        static let lg: CGFloat = 12
    }

    // MARK: Stable dimensions

    enum Size {
        static let stageBarHeight: CGFloat = 30
        static let sidebarThumbWidth: CGFloat = 36
        static let sidebarThumbHeight: CGFloat = 46
        static let thumbWidth: CGFloat = 60
        static let thumbHeight: CGFloat = 78
        static let galleryHeight: CGFloat = 96
        static let promptHeight: CGFloat = 76
        static let progressWidth: CGFloat = 420
        static let inspectorPickerMax: CGFloat = 196
        static let controlHeight: CGFloat = 24
    }

    // MARK: Typography roles (system SF for UI, monospaced digits for parameters)

    enum Typo {
        static let display = Font.system(.title2, weight: .semibold)
        static let title = Font.system(.headline, weight: .semibold)
        static let sectionTitle = Font.system(.subheadline, weight: .semibold)
        static let body = Font.system(.callout)
        static let bodyMedium = Font.system(.callout, weight: .medium)
        static let label = Font.system(.caption, weight: .medium)
        static let caption = Font.system(.caption)
        static let micro = Font.system(.caption2)
        static let number = Font.system(.callout).monospacedDigit()
        static let numberCaption = Font.system(.caption).monospacedDigit()
        static let microNumber = Font.system(.caption2).monospacedDigit()
        static let mono = Font.system(.caption, design: .monospaced)
        static let code = Font.system(.title3, design: .monospaced)
        static let codeBody = Font.system(.body, design: .monospaced)
        static let symbolLarge = Font.system(.title3, weight: .semibold)
    }

    // MARK: Motion (short, state-only feedback; all callers gate on reduce motion)

    enum Motion {
        static let quick = Animation.easeOut(duration: 0.12)
        static let panel = Animation.easeInOut(duration: 0.2)
        static let selection = Animation.easeOut(duration: 0.15)
    }

    // MARK: Helpers

    private static func adaptive(light: UInt32, dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return NSColor(srgbHex: isDark ? dark : light)
        })
    }
}

private extension NSColor {
    convenience init(srgbHex hex: UInt32) {
        self.init(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }
}

// MARK: - Shared primitives

/// One-pixel hairline rule. Use instead of nested boxes to separate groups.
struct Hairline: View {
    var body: some View {
        Rectangle()
            .fill(Theme.rule)
            .frame(height: 1)
            .accessibilityHidden(true)
    }
}

/// Visible keyboard focus outline for custom buttons.
extension View {
    func focusOutline(_ focused: Bool, radius: CGFloat, inset: CGFloat = 0) -> some View {
        overlay {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(Theme.focus, lineWidth: 2)
                .opacity(focused ? 1 : 0)
                .padding(inset)
                .allowsHitTesting(false)
        }
    }
}

/// Sidebar loading row with a stable height.
struct SidebarLoadingRow: View {
    let message: String

    var body: some View {
        HStack(spacing: Theme.Space.x4) {
            ProgressView().controlSize(.small)
            Text(message)
                .font(Theme.Typo.caption)
                .foregroundStyle(Theme.inkSecondary)
        }
        .frame(minHeight: Theme.Size.controlHeight)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(message)
    }
}

/// Sidebar error row: says what failed and offers one recovery action.
struct SidebarErrorRow: View {
    let message: String
    let retryLabel: String
    let retry: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.x3) {
            HStack(alignment: .firstTextBaseline, spacing: Theme.Space.x3) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.warning)
                    .accessibilityHidden(true)
                Text(message)
                    .font(Theme.Typo.caption)
                    .foregroundStyle(Theme.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button(retryLabel, action: retry)
                .controlSize(.small)
                .accessibilityLabel("\(retryLabel): \(message)")
        }
        .padding(.vertical, Theme.Space.x1)
    }
}

/// Compact label + menu picker row for sidebar and inspector footers.
struct LabeledMenuPicker<Content: View>: View {
    let title: String
    let help: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        HStack(spacing: Theme.Space.x4) {
            Text(title)
                .font(Theme.Typo.label)
                .foregroundStyle(Theme.inkSecondary)
                .lineLimit(1)
            Spacer(minLength: Theme.Space.x3)
            content()
                .controlSize(.small)
                .frame(maxWidth: 170, alignment: .trailing)
        }
        .help(help)
    }
}
