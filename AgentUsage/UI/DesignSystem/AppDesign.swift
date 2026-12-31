import AppKit
import SwiftUI

/// Shared visual vocabulary. Provider facts, preferences and commands stay outside this module.
enum AppDesign {
    enum Space {
        static let tight: CGFloat = 2
        static let micro: CGFloat = 3
        static let compact: CGFloat = 4
        static let heading: CGFloat = 5
        static let control: CGFloat = 6
        static let row: CGFloat = 8
        static let label: CGFloat = 10
        static let content: CGFloat = 12
        static let section: CGFloat = 16
        static let page: CGFloat = 20
    }

    enum Window {
        static let login = CGSize(width: 720, height: 600)
        static let loginStep = CGSize(width: 480, height: 320)
    }

    enum Radius {
        static let control: CGFloat = 6
        static let card: CGFloat = 8
    }

    enum FontSize {
        static let page: CGFloat = 22
        static let section: CGFloat = 15
        static let body: CGFloat = 13
        static let detail: CGFloat = 12
        static let metadata: CGFloat = 11
        static let number: CGFloat = 16
        static let compactNumber: CGFloat = 13
    }

    /// 글은 두 앱이 함께 쓰는 Pretendard로, SF Symbols는 시스템 글꼴로 그린다.
    enum Typography {
        static let title = text(FontSize.page, .semibold)
        static let headline = text(FontSize.section, .semibold)
        static let body = text(FontSize.body)
        static let caption = text(FontSize.detail)
        static let metadata = text(FontSize.metadata)
        static let number = text(FontSize.number, .semibold)
        static let compactMetricValue = text(FontSize.compactNumber, .bold)
        static let icon = Font.system(size: FontSize.detail)
        static let setupIcon = Font.system(size: 36)
        static let failureIcon = Font.system(size: 44)
        static let successIcon = Font.system(size: 56)

        static func text(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
            Font.custom(family, fixedSize: size).weight(weight)
        }

        /// 그리기 전에 너비를 잴 때 쓴다.
        static func measuringFont(_ size: CGFloat, _ weight: NSFont.Weight) -> NSFont {
            let traits = [NSFontDescriptor.TraitKey.weight: weight]
            let descriptor = NSFontDescriptor(fontAttributes: [.family: family, .traits: traits])
            return NSFont(descriptor: descriptor, size: size) ?? .systemFont(ofSize: size, weight: weight)
        }

        /// 글꼴을 처음 쓸 때 앱에 든 파일을 이 프로세스에만 등록한다.
        private static let family: String = {
            if let file = Bundle.main.url(forResource: "PretendardVariable", withExtension: "ttf") {
                CTFontManagerRegisterFontsForURL(file as CFURL, .process, nil)
            }
            return "Pretendard Variable"
        }()
    }

    /// 버튼과 고른 것의 색. 밝은 화면에서는 흰 글자와 흰 바탕에서 읽히게 어둡다(5.3:1).
    static let accent = adaptive(light: NSColor(srgbRed: 0x1E / 255, green: 0x7B / 255, blue: 0x34 / 255, alpha: 1), dark: .systemGreen)

    private static func adaptive(light: NSColor, dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light })
    }

    enum Surface {
        static let strongGroup = Color(nsColor: .controlBackgroundColor).opacity(0.55)
        /// 묶음의 바탕과 마우스를 올린 줄
        static let group = Color.primary.opacity(0.05)
        /// 여럿 가운데 고른 것
        static let selected = Color.primary.opacity(0.14)
        static let selectedAccent = accent.opacity(0.14)
        static let track = Color.primary.opacity(0.12)
        static let paceMarker = Color.primary.opacity(0.55)
    }

    enum Text {
        // Keep small secondary text readable on both native content and editable surfaces.
        static let secondary = Color.primary.opacity(0.85)
        static let label = tier(light: 0.68, dark: 0.60)
        static let faint = tier(light: 0.56, dark: 0.48)
        /// 밝은 바탕의 작은 글씨는 원래 주황으로 읽히지 않아 어둡게 섞는다.
        static let warning = adaptive(light: .systemOrange.blended(withFraction: 0.5, of: .black) ?? .systemOrange, dark: .systemOrange)

        private static func tier(light: CGFloat, dark: CGFloat) -> Color {
            Color(
                nsColor: NSColor(name: nil) { appearance in
                    let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                    var resolved = NSColor.labelColor
                    appearance.performAsCurrentDrawingAppearance {
                        resolved = NSColor.labelColor.usingColorSpace(.deviceRGB) ?? .labelColor
                    }
                    return resolved.withAlphaComponent(isDark ? dark : light)
                })
        }

        static func status(_ color: Color, scheme: ColorScheme) -> Color {
            guard scheme == .light else { return color }
            let native = NSColor(color)
            return Color(nsColor: native.blended(withFraction: 0.5, of: .black) ?? native)
        }
    }

    enum Control {
        static let settingsDetailRowHeight: CGFloat = 44
        static let selectionStrokeWidth: CGFloat = 1.5
        static let compactHitSize: CGFloat = 22
    }
}
