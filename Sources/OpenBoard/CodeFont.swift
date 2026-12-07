import AppKit
import CoreText

/// The font of code in notes. Automatic picks the first programming font with ligatures that's
/// installed (Fira Code, JetBrains Mono, …), else SF Mono, which has none. Settings › Appearance
/// can name any installed monospaced family instead, and turn ligatures off.
enum CodeFont {
    /// The setting's value for SF Mono.
    static let systemMono = "system"
    /// Fonts with programming ligatures, in the order Automatic tries them.
    static let ligatureFamilies = [
        "Fira Code", "JetBrains Mono", "Cascadia Code", "Monaspace Neon", "Iosevka", "Victor Mono", "Hasklig",
        "Fira Code Retina",
    ]

    /// The family Automatic uses, or `nil` for SF Mono.
    static var automatic: String? {
        let installed = Set(NSFontManager.shared.availableFontFamilies)
        return ligatureFamilies.first(where: installed.contains)
    }

    /// Installed monospaced families, for the Settings menu.
    static var installedFamilies: [String] {
        NSFontManager.shared.availableFontFamilies.filter { family in
            guard !family.hasPrefix("."),
                  let font = NSFontManager.shared.font(withFamily: family, traits: [], weight: 5, size: 13)
            else { return false }
            return font.isFixedPitch || NSFontManager.shared.traits(of: font).contains(.fixedPitchFontMask)
        }
        .sorted()
    }

    /// The family a setting resolves to, `nil` meaning SF Mono.
    static func family(for setting: String) -> String? {
        switch setting {
        case "": automatic
        case systemMono: nil
        default: setting
        }
    }

    private static var cache: [String: NSFont] = [:]

    /// The code font for `setting` at `size`, with ligatures on or off.
    static func font(_ setting: String, size: CGFloat, ligatures: Bool) -> NSFont {
        let key = "\(setting)|\(size)|\(ligatures)"
        if let cached = cache[key] { return cached }
        let base = family(for: setting).flatMap { NSFontManager.shared.font(withFamily: $0, traits: [], weight: 5, size: size) }
            ?? NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
        // Programming fonts draw their ligatures through contextual alternates as well as ligatures.
        let features: [[NSFontDescriptor.FeatureKey: Int]] = [
            [.typeIdentifier: kLigaturesType, .selectorIdentifier: ligatures ? kCommonLigaturesOnSelector : kCommonLigaturesOffSelector],
            [.typeIdentifier: kContextualAlternatesType, .selectorIdentifier: ligatures ? kContextualAlternatesOnSelector : kContextualAlternatesOffSelector],
        ]
        let descriptor = base.fontDescriptor.addingAttributes([.featureSettings: features])
        let font = NSFont(descriptor: descriptor, size: size) ?? base
        if cache.count > 32 { cache.removeAll() }
        cache[key] = font
        return font
    }
}
