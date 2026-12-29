#if os(macOS)
import AppKit

public typealias PlatformColor = NSColor
public typealias PlatformFont = NSFont
#else
import UIKit

public typealias PlatformColor = UIColor
public typealias PlatformFont = UIFont
#endif

/// The system colors of a diff's code and a check's log, with the same names on both platforms.
extension PlatformColor {
    public static var text: PlatformColor {
        #if os(macOS)
        .labelColor
        #else
        .label
        #endif
    }

    public static var secondaryText: PlatformColor {
        #if os(macOS)
        .secondaryLabelColor
        #else
        .secondaryLabel
        #endif
    }

    public static var tertiaryText: PlatformColor {
        #if os(macOS)
        .tertiaryLabelColor
        #else
        .tertiaryLabel
        #endif
    }

    public static var accent: PlatformColor {
        #if os(macOS)
        .controlAccentColor
        #else
        .tintColor
        #endif
    }

    /// Creates an sRGB color.
    public static func rgb(_ red: Double, _ green: Double, _ blue: Double, alpha: Double = 1) -> PlatformColor {
        #if os(macOS)
        NSColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
        #else
        UIColor(red: red, green: green, blue: blue, alpha: alpha)
        #endif
    }

    /// Creates a color that follows the view's light or dark appearance.
    public static func adaptive(_ color: @escaping @Sendable (_ onDark: Bool) -> PlatformColor) -> PlatformColor {
        #if os(macOS)
        NSColor(name: nil) { color($0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua) }
        #else
        UIColor { color($0.userInterfaceStyle == .dark) }
        #endif
    }
}
