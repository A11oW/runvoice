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
        static let arrowHalfWidth: CGFloat = 7
        static let arrowEdge: CGFloat = 14
        static let arrowOverlap: CGFloat = 1
        static let screenMargin: CGFloat = 16
        static let screenEdge: CGFloat = 8
        static let anchorGap: CGFloat = 4
        static let textInset: CGFloat = 16
        static let textWidthPadding: CGFloat = 32
        static let labelHeight: CGFloat = 18
        static let cornerRadius: CGFloat = 12
    }

    enum Transcribe {
        static let modeRowGap: CGFloat = 8
        static let badgesGap: CGFloat = 6
        static let fileInfoGap: CGFloat = 2
        static let topGap: CGFloat = 10
        static let headerGap: CGFloat = 10
        static let headerTop: CGFloat = 18
        static let contentInset: CGFloat = 20
        static let headerToDrop: CGFloat = 12
        static let dropToStatus: CGFloat = 12
        static let statusRowGap: CGFloat = 8
        static let statusToSearch: CGFloat = 6
        static let searchRowGap: CGFloat = 6
        static let searchToScroll: CGFloat = 8
        static let scrollToBottom: CGFloat = 10
        static let bottomInset: CGFloat = 18
        static let bottomGap: CGFloat = 8
        static let presetRowGap: CGFloat = 8
        static let promptHeaderGap: CGFloat = 8
        static let promptButtonsGap: CGFloat = 8
        static let promptContentGap: CGFloat = 6
        static let promptContainerGap: CGFloat = 8
        static let promptInset = NSSize(width: 6, height: 6)
        static let textInset = NSSize(width: 8, height: 8)
        static let accessorySize = NSSize(width: 320, height: 38)
        static let accessoryGap: CGFloat = 8
        static let accessoryInset: CGFloat = 16
        static let tagRadius: CGFloat = 6
        static let tagInsetX: CGFloat = 8
        static let tagInsetY: CGFloat = 3
        static let cellInset: CGFloat = 12
        static let modePopupWidth: CGFloat = 170
        static let formatPopupWidth: CGFloat = 170
        static let presetPopupWidth: CGFloat = 180
        static let searchFieldWidth: CGFloat = 240
        static let searchButtonWidth: CGFloat = 30
        static let promptHeight: CGFloat = 76
        static let dropHeight: CGFloat = 76
        static let scrollMinHeight: CGFloat = 140
        static let highlightInset: CGFloat = 1
        static let highlightRadius: CGFloat = 10
    }

    enum SamplePanel {
        static let meterRadius: CGFloat = 10
        static let meterMargins = NSSize(width: 12, height: 6)
        static let meterSize = NSSize(width: 180, height: 38)
        static let meterRowGap: CGFloat = 12
        static let buttonsGap: CGFloat = 8
        static let stackGap: CGFloat = 12
        static let topInset: CGFloat = 20
        static let sideInset: CGFloat = 20
        static let closeGap: CGFloat = 12
        static let closeBottomInset: CGFloat = 16
    }

    enum ProviderEditor {
        static let stackGap: CGFloat = 10
        static let kindRowGap: CGFloat = 12
        static let testRowGap: CGFloat = 10
        static let footerGap: CGFloat = 8
        static let compactStackGap: CGFloat = 4
        static let contentTop: CGFloat = 18
        static let contentSide: CGFloat = 18
        static let footerBottomInset: CGFloat = 16
        static let footerToStackGap: CGFloat = 12
    }

    enum UpdateCard {
        static let textOrigin = NSPoint(x: 20, y: 50)
        static let textWidth: CGFloat = 400
        static let textHeight: CGFloat = 55
        static let buttonOrigin = NSPoint(x: 235, y: 12)
        static let buttonSize = NSSize(width: 185, height: 28)
    }

    enum StatusItem {
        static let badgeSize = NSSize(width: 7, height: 7)
        static let badgeInset: CGFloat = 1
    }
}

private extension NSAppearance {
    var isDark: Bool {
        bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }
}
