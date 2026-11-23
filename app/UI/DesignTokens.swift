import AppKit

// MARK: - Токены вёрстки
//
// Размеры, отступы, шрифты и цвета окон приложения. Новые значения добавляются
// сюда, а не литералами в файлах интерфейса. Цвета настроек семантические и
// адаптируются к теме через NSColor(name:).

enum DesignTokens {
    enum Window {
        static let settings = NSSize(width: 1160, height: 780)
        static let settingsMinimum = NSSize(width: 1020, height: 680)
        static let transcribe = NSSize(width: 820, height: 760)
        static let transcribeMinimum = NSSize(width: 680, height: 680)
        static let providerEditor = NSSize(width: 540, height: 510)
        static let samplePanel = NSSize(width: 620, height: 340)
        static let updateCard = NSSize(width: 440, height: 120)
        static let fallbackScreen = NSSize(width: 1440, height: 900)
    }

    enum Settings {
        static let sidebarWidth: CGFloat = 236
        static let contentMaxWidth: CGFloat = 700
        static let pageInset: CGFloat = 24
        static let sectionSpacing: CGFloat = 22
        static let sectionTitleSpacing: CGFloat = 8
        static let cardCornerRadius: CGFloat = 10
        static let cardBorderWidth: CGFloat = 1
        static let tablePanelHeight: CGFloat = 32
        static let rowHorizontalInset: CGFloat = 16
        static let rowVerticalInset: CGFloat = 11
        static let controlSpacing: CGFloat = 8

        static var pageBackground: NSColor {
            NSColor(name: "SettingsPageBackground") { appearance in
                appearance.isDark ? NSColor(srgbRed: 0.118, green: 0.118, blue: 0.122, alpha: 1)
                                  : NSColor(srgbRed: 0.984, green: 0.984, blue: 0.992, alpha: 1)
            }
        }

        static var cardBackground: NSColor {
            NSColor(name: "SettingsCardBackground") { appearance in
                appearance.isDark ? NSColor(srgbRed: 0.173, green: 0.173, blue: 0.180, alpha: 1)
                                  : NSColor(srgbRed: 0.961, green: 0.961, blue: 0.969, alpha: 1)
            }
        }

        static var cardBorder: NSColor {
            NSColor(name: "SettingsCardBorder") { appearance in
                appearance.isDark ? NSColor(srgbRed: 72 / 255, green: 72 / 255, blue: 79 / 255, alpha: 1)
                                  : NSColor(srgbRed: 217 / 255, green: 217 / 255, blue: 223 / 255, alpha: 1)
            }
        }

        static var rowSeparator: NSColor {
            NSColor(name: "SettingsRowSeparator") { appearance in
                appearance.isDark ? NSColor(white: 1, alpha: 0.10)
                                  : NSColor(white: 0, alpha: 0.08)
            }
        }

        static var sidebarSelection: NSColor {
            NSColor(name: "SettingsSidebarSelection") { appearance in
                appearance.isDark ? NSColor(white: 1, alpha: 0.17)
                                  : NSColor(white: 0, alpha: 0.11)
            }
        }

        static var sidebarHover: NSColor {
            NSColor(name: "SettingsSidebarHover") { appearance in
                NSColor(white: appearance.isDark ? 1 : 0, alpha: 0.05)
            }
        }

        static var iconHover: NSColor {
            NSColor(name: "SettingsIconHover") { appearance in
                NSColor(white: appearance.isDark ? 1 : 0, alpha: appearance.isDark ? 0.08 : 0.06)
            }
        }

        static var iconRest: NSColor {
            NSColor(srgbRed: 142 / 255, green: 142 / 255, blue: 147 / 255, alpha: 1)
        }

        static var iconActive: NSColor {
            NSColor(name: "SettingsIconActive") { appearance in
                appearance.isDark ? NSColor(srgbRed: 245 / 255, green: 245 / 255, blue: 247 / 255, alpha: 1)
                                  : NSColor(srgbRed: 29 / 255, green: 29 / 255, blue: 31 / 255, alpha: 1)
            }
        }

        static var footerBackground: NSColor {
            NSColor(name: "SettingsFooterBackground") { appearance in
                appearance.isDark ? NSColor(srgbRed: 0.118, green: 0.118, blue: 0.122, alpha: 1)
                                  : NSColor(srgbRed: 0.984, green: 0.984, blue: 0.992, alpha: 1)
            }
        }
    }

    enum HUD {
        static let recordingWidth: CGFloat = 360
        static let rowHeight: CGFloat = 40
        static let padding: CGFloat = 14
        static let actionSize: CGFloat = 22 // область нажатия; геометрия строки сохраняется
        static let recordingButtonDiameter: CGFloat = 18
        static let recordingGlyphSize: CGFloat = 8
        static let actionGap: CGFloat = 8
        static let timerX = padding + actionSize * 2 + actionGap + 8
        static let iconSize: CGFloat = 20
        static let applicationIconSize: CGFloat = 16
        static let spectrumSize = NSSize(width: 72, height: 24)
        static let titleFont = NSFont.systemFont(ofSize: 12, weight: .medium)
    }

    enum HUDTranscript {
        static let font = NSFont.systemFont(ofSize: 13)
        static let lineHeight = ceil(NSLayoutManager().defaultLineHeight(for: font))
    }

    enum StatusHint {
        static let bodyHeight: CGFloat = 42
        static let arrowHeight: CGFloat = 7
    }
}

private extension NSAppearance {
    var isDark: Bool {
        bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }
}
