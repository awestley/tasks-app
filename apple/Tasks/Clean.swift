import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// Clean design tokens, matching web/src/clean.css. Each color has a light and a dark value.
enum Clean {

    static let canvas = Color(light: "f1f1f2", dark: "18181a")         // bg-canvas
    static let surface = Color(light: "ffffff", dark: "0a0a0b")        // bg-surface
    static let subtle = Color(light: "f6f6f7", dark: "161618")         // bg-subtle
    static let muted = Color(light: "ececee", dark: "26262a")          // bg-muted
    /// The strongest fill: primary buttons and checked boxes. Text on it is textInverse.
    static let inverse = Color(light: "0f0f10", dark: "fafafa")        // bg-inverse
    static let textInverse = Color(light: "ffffff", dark: "0a0a0b")    // text-inverse

    /// Segmented tracks and the segment raised on them, as in the web's space switch.
    static let track = Color(light: "0f0f10", dark: "fafafa").opacity(0.07)
    static let raised = Color(light: "ffffff", dark: "45454c")

    static let border = Color(light: "e6e6e9", dark: "26262b")         // border
    static let borderStrong = Color(light: "d4d4d8", dark: "3a3a40")   // border-strong
    static let borderControl = Color(light: "85858e", dark: "76767f")  // border-control

    static let text = Color(light: "0f0f10", dark: "fafafa")           // text
    static let textSecondary = Color(light: "52525b", dark: "b4b4bd")  // text-secondary
    static let textMuted = Color(light: "696972", dark: "9a9aa3")      // text-muted

    /// The one brand hue, the red of the book icon: Add task, the selected view, links and progress.
    static let accent = Color(light: "d1372f", dark: "ff7066")         // accent
    static let accentSoft = Color(light: "fdeeea", dark: "3b1c19")     // accent-soft: the selected view, selected rows
    static let success = Color(light: "157a3b", dark: "4ade80")        // success: done, live, on
    static let warning = Color(light: "c2410c", dark: "fb923c")        // warning: in progress, new
    static let danger = Color(light: "d32222", dark: "f87171")         // danger: declined, failed
    static let sky = Color(light: "0369a1", dark: "7dd3fc")            // sky: keyboard focus
    static let skySoft = Color(light: "e0f2fe", dark: "0c2a3d")        // sky-soft

    /// The sidebar: a warm paper tone beside the white list, as in Todoist.
    static let sidebar = Color(light: "fcfaf8", dark: "141414")
    /// The list beside the sidebar. Dark mode lifts it off pure black so rows and dividers read.
    static let page = Color(light: "ffffff", dark: "1e1e1e")
    /// Under the pointer: rows and sidebar items.
    static let hover = Color(light: "0f0f10", dark: "fafafa").opacity(0.05)
    /// The hairline between task rows.
    static let rowDivider = Color(light: "0f0f10", dark: "fafafa").opacity(0.08)

    /// View and date colors, as in Todoist: Inbox blue, Today green, Upcoming purple, All tasks orange.
    static let blue = Color(light: "246fe0", dark: "5297ff")
    static let green = Color(light: "058527", dark: "25b84c")
    static let purple = Color(light: "692fc2", dark: "a970ff")
    static let orange = Color(light: "ad6200", dark: "ff9a14")

    static let radiusSM: CGFloat = 6
    static let radiusMD: CGFloat = 8                                    // buttons, inputs, nav items
    static let radiusLG: CGFloat = 12                                   // cards, rows
    static let radiusXL: CGFloat = 16                                   // modals and large panels

    /// Checkbox color for a task priority, as in Todoist: urgent red, high orange, medium blue, normal gray.
    static func priority(_ value: Int) -> Color {
        switch value {
        case 1: Color(light: "d1453b", dark: "ff7066")
        case 2: Color(light: "eb8909", dark: "ff9a14")
        case 3: blue
        default: borderControl
        }
    }
}

/// A priority choice in a menu: the flag in its priority color, as in Todoist.
/// System menus draw SwiftUI symbols as white templates and ignore foregroundStyle and tint,
/// so the flag is a platform image drawn in its own color for the current appearance.
struct PriorityMenuLabel: View {
    let value: Int
    let name: String
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Label { Text(name) } icon: { flag }
    }

    private var symbol: String { value == 4 ? "flag" : "flag.fill" }

    /// A plain bitmap, not a symbol image: menus re-template symbol images, even pre-colored ones.
    private var flag: Image {
        #if os(iOS)
        let traits = UITraitCollection(userInterfaceStyle: scheme == .dark ? .dark : .light)
        let color = UIColor(Clean.priority(value)).resolvedColor(with: traits)
        guard let symbolImage = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(textStyle: .body))?
            .withTintColor(color, renderingMode: .alwaysOriginal) else { return Image(systemName: symbol) }
        let bitmap = UIGraphicsImageRenderer(size: symbolImage.size).image { _ in symbolImage.draw(at: .zero) }
        return Image(uiImage: bitmap.withRenderingMode(.alwaysOriginal))
        #else
        var color = NSColor(Clean.priority(value))
        NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance {
            color = color.usingColorSpace(.sRGB) ?? color
        }
        guard let symbolImage = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)) else { return Image(systemName: symbol) }
        let fill = color
        let bitmap = NSImage(size: symbolImage.size, flipped: false) { rect in
            symbolImage.draw(in: rect)
            fill.set()
            rect.fill(using: .sourceAtop)
            return true
        }
        bitmap.isTemplate = false
        return Image(nsImage: bitmap)
        #endif
    }
}

/// The primary action: the inverse fill with medium-weight text, radius-md.
struct CleanPrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.medium))
            .foregroundStyle(Clean.textInverse)
            .padding(.horizontal, 16)
            .frame(minHeight: 44)
            .background(Clean.inverse, in: RoundedRectangle(cornerRadius: Clean.radiusMD, style: .continuous))
            .opacity(isEnabled ? (configuration.isPressed ? 0.88 : 1) : 0.5)
            .contentShape(RoundedRectangle(cornerRadius: Clean.radiusMD, style: .continuous))
    }
}

/// The sign-in screen's one action: the same fill as the primary button, sized and rounded to sit with
/// Apple's Sign in with Apple button.
struct SignInButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: Clean.radiusLG, style: .continuous)
        configuration.label
            .font(.body.weight(.semibold))
            .foregroundStyle(Clean.textInverse)
            .padding(.horizontal, 16)
            .background(Clean.inverse, in: shape)
            .opacity(isEnabled ? (configuration.isPressed ? 0.88 : 1) : 0.5)
            .contentShape(shape)
    }
}

/// The secondary action: bg-surface with a border-strong hairline, radius-md.
struct CleanSecondaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: Clean.radiusMD, style: .continuous)
        configuration.label
            .font(.body.weight(.medium))
            .foregroundStyle(isEnabled ? Clean.text : Clean.textMuted)
            .padding(.horizontal, 16)
            .frame(minHeight: 44)
            .background(configuration.isPressed || !isEnabled ? Clean.subtle : Clean.surface, in: shape)
            .overlay(shape.stroke(Clean.borderStrong))
            .contentShape(shape)
    }
}

extension Color {
    init(light: String, dark: String) {
        #if os(iOS)
        self.init(uiColor: UIColor { traits in
            UIColor(Color(hex: traits.userInterfaceStyle == .dark ? dark : light))
        })
        #else
        self.init(nsColor: NSColor(name: nil) { appearance in
            NSColor(Color(hex: appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light))
        })
        #endif
    }
}
