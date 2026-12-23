import AppKit
import os
import SwiftUI
import StryvCore

/// The one source for how a category looks. Every tone is a small family drawn from one hue:
/// a solid `base` for marks people compare (swatches, legend dots, meters, chart segments),
/// a pale `glow` and a dark `deep` that only larger surfaces use, for a soft tonal bloom.
///
/// Stored category colors are never rewritten. Built-in and earlier default colors are
/// presented through the curated tones (`legacy`); any other stored color keeps its exact
/// value as `base`, with a glow and depth derived from its hue.
struct CategoryTone: Equatable, Sendable {
    /// Display name for the swatch, like "Jade".
    let name: String
    /// "#RRGGBB" of `base`: what the color editor saves and compares.
    let hex: String
    let base: Color
    let glow: Color
    let deep: Color
    /// `base` lifted a little toward `glow`, and settled a little toward `deep`.
    let lift: Color
    let shade: Color

    fileprivate init(name: String, base: UInt32, glow: UInt32, deep: UInt32) {
        self.init(name: name, base: RGB(base), glow: RGB(glow), deep: RGB(deep))
    }

    fileprivate init(name: String, base: RGB, glow: RGB, deep: RGB) {
        self.name = name
        hex = base.hex
        self.base = base.color
        self.glow = glow.color
        self.deep = deep.color
        lift = base.mixed(with: glow, by: 0.3).color
        shade = base.mixed(with: deep, by: 0.34).color
    }

    /// Top to bottom depth for a bar segment: lifted at the top, settled at the foot.
    var sheen: LinearGradient {
        LinearGradient(colors: [lift, base, shade], startPoint: .top, endPoint: .bottom)
    }

    /// A diagonal glow-to-depth blend for a chip or swatch large enough to show it.
    var depth: LinearGradient {
        LinearGradient(
            stops: [.init(color: glow, location: 0), .init(color: base, location: 0.42), .init(color: deep, location: 1)],
            startPoint: .topLeading, endPoint: .bottomTrailing
        )
    }
}

enum CategoryPalette {
    // MARK: Tones

    static let jade = CategoryTone(name: "Jade", base: 0x70C097, glow: 0xCDE8C0, deep: 0x006A61)
    static let lagoon = CategoryTone(name: "Lagoon", base: 0x66C4CC, glow: 0xC0F0EB, deep: 0x1A5D7A)
    static let azure = CategoryTone(name: "Azure", base: 0x7EADEC, glow: 0xC3E5FE, deep: 0x384E8F)
    static let periwinkle = CategoryTone(name: "Periwinkle", base: 0x9D9BE7, glow: 0xDDD4FC, deep: 0x4D4084)
    static let orchid = CategoryTone(name: "Orchid", base: 0xC690D7, glow: 0xE6D5FC, deep: 0x6D3562)
    static let berry = CategoryTone(name: "Berry", base: 0xCD568B, glow: 0xFEBDC6, deep: 0x692256)
    static let blush = CategoryTone(name: "Blush", base: 0xEAA4B2, glow: 0xFFDFDE, deep: 0x854565)
    static let coral = CategoryTone(name: "Coral", base: 0xEF8C77, glow: 0xFFDDC7, deep: 0x84343F)
    static let amber = CategoryTone(name: "Amber", base: 0xE8AE69, glow: 0xF7E6C3, deep: 0x885531)
    static let citron = CategoryTone(name: "Citron", base: 0xDCCC70, glow: 0xF3F1CB, deep: 0x5D6A33)
    static let steel = CategoryTone(name: "Steel", base: 0x92A7BD, glow: 0xCDD9E4, deep: 0x465369)
    /// Break: a cool neutral that sits back.
    static let graphite = CategoryTone(name: "Graphite", base: 0x868D93, glow: 0xB9BEC2, deep: 0x3D4348)
    /// Uncategorized: a warm neutral, apart from Break.
    static let stone = CategoryTone(name: "Stone", base: 0xACA195, glow: 0xDAD3CA, deep: 0x564B42)

    /// Offered when adding or recoloring a category, in hue order.
    static let swatches: [CategoryTone] = [
        jade, lagoon, azure, periwinkle, orchid, berry, blush, coral, amber, citron, steel,
    ]

    /// Apps and websites ranked in the Apps & Sites view, spread so neighbors never share a hue.
    static let rankTones: [CategoryTone] = [azure, coral, jade, amber, orchid, lagoon]
    /// Everything past the ranked apps and websites.
    static let otherTone = CategoryTone(name: "Other", base: 0x5E6470, glow: 0x8E94A0, deep: 0x30343C)

    // MARK: Resolving a category

    /// A stored color from an earlier default palette, shown as its curated tone. It applies
    /// only while the color is still exactly the old value, so a recolor always wins.
    private struct Legacy {
        let id: String?
        let name: String?
        let hex: String
        let tone: CategoryTone
    }

    private static let legacy: [Legacy] = [
        .init(id: "work", name: "Work", hex: "#95B99B", tone: jade),
        .init(id: "creative", name: "Creative", hex: "#CCA4DA", tone: orchid),
        .init(id: "learning", name: "Learning", hex: "#91BCE5", tone: azure),
        .init(id: "communication", name: "Communication", hex: "#DBB581", tone: amber),
        .init(id: "personal", name: "Personal", hex: "#A5A6DC", tone: periwinkle),
        .init(id: "entertainment", name: "Entertainment", hex: "#E59893", tone: coral),
        .init(id: "browsing", name: "Browsing", hex: "#83C0A6", tone: lagoon),
        .init(id: ActivityDefaults.breakID, name: "Break", hex: "#8E9A9D", tone: graphite),
        .init(id: ActivityDefaults.uncategorizedID, name: "Uncategorized", hex: "#B2A99E", tone: stone),
        // Categories people added themselves have local IDs, so these match by name.
        .init(id: nil, name: "AI & Writing", hex: "#ECABCC", tone: blush),
        .init(id: nil, name: "Planning", hex: "#E7CE7F", tone: citron),
        .init(id: nil, name: "Utilities", hex: "#A3AEC0", tone: steel),
        .init(id: nil, name: "Music", hex: "#C03180", tone: berry),
    ]

    private static let curatedByHex: [String: CategoryTone] = Dictionary(
        ([graphite, stone] + swatches).map { ($0.hex, $0) }, uniquingKeysWith: { first, _ in first }
    )

    /// Tones already resolved. Every mark and label on the dashboard asks for one.
    private static let resolved = OSAllocatedUnfairLock(initialState: [ToneKey: CategoryTone]())

    private struct ToneKey: Hashable {
        let id: String
        let name: String
        let hex: String
    }

    /// The tone a category is drawn in.
    static func tone(for category: ActivityCategory) -> CategoryTone {
        let key = ToneKey(id: category.id, name: category.name, hex: category.colorHex)
        if let tone = resolved.withLock({ $0[key] }) { return tone }
        let tone = resolveTone(for: category)
        resolved.withLock { $0[key] = tone }
        return tone
    }

    private static func resolveTone(for category: ActivityCategory) -> CategoryTone {
        let hex = normalized(category.colorHex)
        let match = legacy.first { entry in
            entry.hex == hex && (entry.id == category.id
                || entry.name.map { $0.caseInsensitiveCompare(category.name) == .orderedSame } == true)
        }
        return match?.tone ?? tone(hex: hex)
    }

    /// The curated tone with this base color, or one derived from it that keeps it exactly.
    static func tone(hex: String) -> CategoryTone {
        let hex = normalized(hex)
        if let curated = curatedByHex[hex] { return curated }
        guard let value = UInt32(hex.dropFirst(), radix: 16), hex.count == 7 else { return steel }
        return derived(from: RGB(value), hex: hex)
    }

    /// "#RRGGBB", uppercased, from "rrggbb" or "#RRGGBB".
    static func normalized(_ hex: String) -> String {
        let cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "#", with: "")
        return "#" + cleaned.uppercased()
    }

    /// A custom color keeps its exact value and hue: a paler, softer glow above it and a darker,
    /// slightly richer depth below.
    private static func derived(from base: RGB, hex: String) -> CategoryTone {
        let ns = NSColor(srgbRed: base.r, green: base.g, blue: base.b, alpha: 1)
        var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0, alpha: CGFloat = 0
        ns.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
        let glow = NSColor(
            hue: hue, saturation: saturation * 0.4, brightness: brightness + (1 - brightness) * 0.65, alpha: 1
        )
        let deep = NSColor(
            hue: hue, saturation: min(1, saturation * 1.1 + 0.08), brightness: brightness * 0.5, alpha: 1
        )
        return CategoryTone(name: hex, base: base, glow: RGB(glow), deep: RGB(deep))
    }
}

extension ActivityCategory {
    /// The category's full tone. Use `color` for small solid marks.
    var tone: CategoryTone { CategoryPalette.tone(for: self) }
    /// The solid color the category is shown in everywhere.
    var color: Color { tone.base }
}

// MARK: - Surfaces

/// A soft tonal wash for a large tinted surface, like a timeline block: the base color blooming
/// from the leading edge, settling into its depth across the width. Text stays on top of it.
struct CategoryWash: View {
    let tone: CategoryTone
    var opacity: Double

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [tone.base.opacity(opacity), tone.deep.opacity(opacity * 0.85)],
                startPoint: .leading, endPoint: .trailing
            )
            EllipticalGradient(
                colors: [tone.glow.opacity(opacity * 0.55), tone.glow.opacity(0)],
                center: .topLeading, startRadiusFraction: 0, endRadiusFraction: 0.6
            )
        }
        .allowsHitTesting(false)
    }
}

/// A blurred halo of one tone, for a single focal chart. Use one per panel at most.
struct CategoryBloom: View {
    let tone: CategoryTone
    var opacity: Double = 0.2

    var body: some View {
        // Sized to its frame, so it can sit behind a ring and spill a little past it.
        Circle()
            .fill(
                RadialGradient(
                    stops: [
                        .init(color: tone.deep.opacity(opacity * 0.6), location: 0.45),
                        .init(color: tone.base.opacity(opacity), location: 0.72),
                        .init(color: tone.base.opacity(0), location: 1),
                    ],
                    center: .center, startRadius: 0, endRadius: 135
                )
            )
            .blur(radius: 18)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// A rounded chip in a tone's glow-to-depth blend: the Settings swatch and color choices.
struct CategoryToneChip: View {
    let tone: CategoryTone
    var size: CGFloat = 24
    var circle = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: circle ? size / 2 : size * 0.3, style: .continuous)
        shape
            .fill(tone.base)
            .overlay(shape.fill(tone.depth).opacity(0.9))
            .overlay(shape.strokeBorder(Color.white.opacity(0.16), lineWidth: 1))
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

// MARK: - Color math

private struct RGB: Equatable, Sendable {
    let r: CGFloat
    let g: CGFloat
    let b: CGFloat

    init(r: CGFloat, g: CGFloat, b: CGFloat) {
        self.r = r
        self.g = g
        self.b = b
    }

    init(_ hex: UInt32) {
        r = CGFloat((hex >> 16) & 0xFF) / 255
        g = CGFloat((hex >> 8) & 0xFF) / 255
        b = CGFloat(hex & 0xFF) / 255
    }

    init(_ color: NSColor) {
        let srgb = color.usingColorSpace(.sRGB) ?? color
        r = max(0, min(1, srgb.redComponent))
        g = max(0, min(1, srgb.greenComponent))
        b = max(0, min(1, srgb.blueComponent))
    }

    var color: Color { Color(.sRGB, red: Double(r), green: Double(g), blue: Double(b), opacity: 1) }

    var hex: String {
        func byte(_ value: CGFloat) -> Int { max(0, min(255, Int((value * 255).rounded()))) }
        return String(format: "#%02X%02X%02X", byte(r), byte(g), byte(b))
    }

    func mixed(with other: RGB, by amount: CGFloat) -> RGB {
        RGB(r: r + (other.r - r) * amount, g: g + (other.g - g) * amount, b: b + (other.b - b) * amount)
    }
}
