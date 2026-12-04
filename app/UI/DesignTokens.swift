import AppKit

// MARK: - Токены вёрстки
//
// Размеры, отступы, шрифты и цвета окон приложения. Новые значения добавляются
// сюда, а не литералами в файлах интерфейса. Цвета настроек семантические и
// адаптируются к теме через NSColor(name:).

enum DesignTokens {
    enum Color {
        static let hudBackground = NSColor(calibratedWhite: 0.055, alpha: 0.98)
        static let hintBackground = NSColor(white: 0.035, alpha: 0.98)
        static let hudTranscriptAlpha: CGFloat = 0.88
        static let hudSpectrumAlpha: CGFloat = 0.88
        static let hudSecondaryAlpha: CGFloat = 0.64
        static let hudTimerAlpha: CGFloat = 0.82
        static let hudNeutralAccentAlpha: CGFloat = 0.9
        static let hudRecordRed = NSColor(srgbRed: 0.91, green: 0.26, blue: 0.24, alpha: 1)
        static let hudStopAlpha: CGFloat = 1
        static let hudStopHoverAlpha: CGFloat = 0.8
        static let hudPauseFill = NSColor(white: 0.23, alpha: 1)
        static let spinnerMinAlpha: CGFloat = 0.15
        static let spinnerAlphaRange: CGFloat = 0.8
        static let auraMinAlpha: CGFloat = 0.16
        static let auraAlphaRange: CGFloat = 0.28
        static let samplePanelMeterFill = NSColor(white: 0.07, alpha: 1)
        static let transcribeNeutralAlpha: CGFloat = 0.65
        static let transcribeWarningAlpha: CGFloat = 0.16
        static let dropHighlightAlpha: CGFloat = 0.08
    }

    enum Typography {
        static let pageTitle = NSFont.systemFont(ofSize: 22, weight: .semibold)
        static let pageSubtitle = NSFont.systemFont(ofSize: 12.5)
        static let controlText = NSFont.systemFont(ofSize: 12.5)
        static let sectionTitle = NSFont.systemFont(ofSize: 13, weight: .semibold)
        static let rowTitle = NSFont.systemFont(ofSize: 13)
        static let bodyText = NSFont.systemFont(ofSize: 13)
        static let rowSubtitle = NSFont.systemFont(ofSize: 11.5)
        static let footnote = NSFont.systemFont(ofSize: 11)
        static let footnoteDigits = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        static let footnoteMonospaced = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        static let caption = NSFont.systemFont(ofSize: 10)
        static let captionMedium = NSFont.systemFont(ofSize: 10, weight: .medium)
        static let captionDigits = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular)
        static let sidebarGroup = NSFont.systemFont(ofSize: 10.5, weight: .semibold)
        static let small = NSFont.systemFont(ofSize: 12)
        static let smallDigits = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        static let monospacedText = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        static let bodyDigits = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        static let bodyDigitsSemibold = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
        static let transcriptText = NSFont.systemFont(ofSize: 14)
        static let dialogTitle = NSFont.boldSystemFont(ofSize: 14)
        static let fileName = NSFont.systemFont(ofSize: 13, weight: .medium)
        static let sampleTitle = NSFont.systemFont(ofSize: 15, weight: .semibold)
        static let sampleTimer = NSFont.monospacedDigitSystemFont(ofSize: 15, weight: .medium)
        static let sampleIndicator = NSFont.systemFont(ofSize: 17)
    }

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
        static let pageContentTop: CGFloat = 8
        static let headerTop: CGFloat = 22
        static let titleSubtitleGap: CGFloat = 3
        static let subtitleToScroll: CGFloat = 10
        static let versionLeading: CGFloat = 18
        static let versionBottom: CGFloat = 12
        static let accessLabelWidth: CGFloat = 130
        static let providerNoteWidth: CGFloat = 520
        static let itemsSuffixWidth: CGFloat = 90
        static let daysSuffixWidth: CGFloat = 60
        static let historyStatusWidth: CGFloat = 160
        static let subtitleWidth: CGFloat = 430
        static let footnoteWidth: CGFloat = 660
        static let dependencyGap: CGFloat = 4
        static let apiStatusGap: CGFloat = 5
        static let listGap: CGFloat = 6
        static let searchRowGap: CGFloat = 8
        static let detailHeaderGap: CGFloat = 12
        static let labelsGap: CGFloat = 2
        static let actionsGap: CGFloat = 4
        static let rowStackGap: CGFloat = 2
        static let buttonsGap: CGFloat = 8
        static let textVerticalInset: CGFloat = 8
        static let addRowGap: CGFloat = 8
        static let hoverRadius: CGFloat = 6
        static let rowControlGap: CGFloat = 14
        static let rowTextGap: CGFloat = 2
        static let contentRowInset: CGFloat = 10
        static let disclosureGap: CGFloat = 8
        static let chevronWidth: CGFloat = 10
        static let disclosureHeaderGap: CGFloat = 6
        static let disclosureContentGap: CGFloat = 8
        static let sidebarItemHeight: CGFloat = 30
        static let sidebarItemRadius: CGFloat = 7
        static let sidebarIconLeading: CGFloat = 9
        static let sidebarIconSize: CGFloat = 20
        static let sidebarIconTrailing: CGFloat = 6
        static let defaultColumnWidth: CGFloat = 120
        static let iconRadius: CGFloat = 5
        static let glyphInset: CGFloat = 4
        static let glyphSize: CGFloat = 12
        static let sidebarListGap: CGFloat = 3
        static let sidebarSearchTop: CGFloat = 14
        static let sidebarSideInset: CGFloat = 10
        static let sidebarSearchHeight: CGFloat = 32
        static let sidebarListTop: CGFloat = 14
        static let sidebarEmptyTop: CGFloat = 10
        static let sidebarEmptySide: CGFloat = 16
        static let sidebarSpacer: CGFloat = 9
        static let footerGap: CGFloat = 10
        static let footerResetGap: CGFloat = 14
        static let footerSide: CGFloat = 20
        static let hairline: CGFloat = 0.5
        static let dividerWidth: CGFloat = 0.5
        static let dividerInset: CGFloat = 5
        static let dividerTrim: CGFloat = 10
        static let ruleThickness: CGFloat = 1
        static let tableEmptyInset: CGFloat = 8
        static let headerRowInset: CGFloat = 6
        static let footerRowInset: CGFloat = 4
        static let iconButtonWidth: CGFloat = 28
        static let previewCountLabelWidth: CGFloat = 220
        static let previewControlsGap: CGFloat = 10
        static let previewHeaderGap: CGFloat = 8
        static let previewRowGap: CGFloat = 8
        static let updateStatusWidth: CGFloat = 430
        static let apiStatusWidth: CGFloat = 260
        static let apiModelWidth: CGFloat = 430
        static let apiProfileWidth: CGFloat = 430
        static let promptStatusWidth: CGFloat = 300
        static let vocabularyErrorWidth: CGFloat = 460
        static let rowIconPointSize: CGFloat = 13
        static let statusRowInset: CGFloat = 8
        static let footerHeight: CGFloat = 52
        static let micPopupWidth: CGFloat = 240
        static let micSubtitleWidth: CGFloat = 290
        static let micTestRowInset: CGFloat = 6
        static let accessRowInset: CGFloat = 12
        static let totalSlotWidth: CGFloat = 24
        static let totalRowInset: CGFloat = 8
        static let iconSlot: CGFloat = 24
        static let apiPortWidth: CGFloat = 80
        static let activitySize: CGFloat = 12
        static let apiSubtitleWidth: CGFloat = 278
        static let apiThresholdWidth: CGFloat = 200
        static let menuOffset: CGFloat = 4
        static let providerSubtitleWidth: CGFloat = 250
        static let engineSubtitleWidth: CGFloat = 300
        static let historySearchWidth: CGFloat = 240
        static let historyFieldWidth: CGFloat = 56
        static let detailScrollHeight: CGFloat = 130
        static let engineRowInset: CGFloat = 12
        static let progressBarHeight: CGFloat = 6
        static let progressBarWidth: CGFloat = 106
        static let buttonsRowInset: CGFloat = 8
        static let hotkeyButtonWidth: CGFloat = 190
        static let inputHeight: CGFloat = 74
        static let addRowInset: CGFloat = 8
        static let countFieldWidth: CGFloat = 46
        static let checkColumnWidth: CGFloat = 36
        static let providerNameWidth: CGFloat = 286
        static let providerTypeWidth: CGFloat = 125
        static let providerModelWidth: CGFloat = 165
        static let providerActionsWidth: CGFloat = 60
        static let providersTableHeight: CGFloat = 190
        static let historyDateWidth: CGFloat = 135
        static let historyTextWidth: CGFloat = 483
        static let activeColumnWidth: CGFloat = 34
        static let localModelWidth: CGFloat = 300
        static let modelSizeWidth: CGFloat = 92
        static let localActionsWidth: CGFloat = 232
        static let localTableRowHeight: CGFloat = 44
        static let localTableHeight: CGFloat = 157
        static let catalogModelWidth: CGFloat = 340
        static let catalogStatusWidth: CGFloat = 181
        static let catalogActionsWidth: CGFloat = 96
        static let catalogTableRowHeight: CGFloat = 52
        static let catalogTableHeight: CGFloat = 182
        static let vocabularyTermWidth: CGFloat = 580
        static let tableRowHeight: CGFloat = 28
        static let tableDefaultHeight: CGFloat = 220
        static let tableFooterGap: CGFloat = 7
        static let scrollSectionOffset: CGFloat = 24
        static let apiModelPopupMaxWidth: CGFloat = 380
        static let providerPopupMaxWidth: CGFloat = 330
        static let improvePromptHeight: CGFloat = 170
        static let summaryPromptHeight: CGFloat = 150
        static let fixPromptHeight: CGFloat = 220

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
        static let screenMargin: CGFloat = 16
        static let transcriptReserve: CGFloat = 10
        static let transcriptPadding: CGFloat = 4
        static let bodyBottomPadding: CGFloat = 6
        static let textMinWidth: CGFloat = 40
        static let iconCenterOffset: CGFloat = 10
        static let spinnerInset: CGFloat = 2
        static let spinnerCenterOffset: CGFloat = 8
        static let spinnerSize: CGFloat = 16
        static let applicationIconX: CGFloat = 42
        static let applicationIconCenterOffset: CGFloat = 8
        static let titleXWithApplication: CGFloat = 64
        static let transcriptBottom: CGFloat = 10
        static let timerWidth: CGFloat = 56
        static let spectrumMinWidth: CGFloat = 12
        static let spectrumReserve: CGFloat = 122
        static let initialTextX: CGFloat = 50
        static let placementGap: CGFloat = 10
        static let bubbleCornerRadius: CGFloat = 18
        static let initialWidth: CGFloat = 330
        static let auraExtra: CGFloat = 1
        static let pauseBarCenterOffset: CGFloat = 4
        static let initialLabelY: CGFloat = 22
        static let initialLabelInset: CGFloat = 66
        static let initialLabelHeight: CGFloat = 20
        static let initialTimerY: CGFloat = 8
        static let initialTimerWidth: CGFloat = 44
        static let initialTimerHeight: CGFloat = 12
        static let stopDiameter: CGFloat = 10
        static let stopRadius: CGFloat = 1.5
        static let pauseBarWidth: CGFloat = 4
        static let pauseBarOffset: CGFloat = 8
        static let pauseBarMorph: CGFloat = 2
        static let pauseBarOuterMorph: CGFloat = 3
        static let auraGap: CGFloat = 1.5
        static let spinnerSegments = 12
        static let spinnerRadiusInset: CGFloat = 1
        static let spinnerLineWidth: CGFloat = 1.5
        static let spinnerRadiusRatio: CGFloat = 0.58
        static let barMinWidth: CGFloat = 1
        static let barMaxWidth: CGFloat = 2
        static let barGap: CGFloat = 1.5
        static let barMinHeight: CGFloat = 1
        static let placementMargin: CGFloat = 8
        static let iconGap: CGFloat = 8
        static let applicationGap: CGFloat = 6
        static let transcriptBlockGap: CGFloat = 8
        static let maximumHeightPadding: CGFloat = 2
        static let timerFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
    }

    enum HUDTranscript {
        static let font = NSFont.systemFont(ofSize: 13)
        static let measureMinWidth: CGFloat = 20
        static let measureInset: CGFloat = 4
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
        static let labelFont = NSFont.systemFont(ofSize: 13, weight: .medium)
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
        static let dashedLineWidth: CGFloat = 1.5
        static let dashLength: CGFloat = 6
        static let dashGap: CGFloat = 4
        static let modePopupWidth: CGFloat = 170
        static let formatPopupWidth: CGFloat = 170
        static let presetPopupWidth: CGFloat = 180
        static let searchFieldWidth: CGFloat = 240
        static let searchButtonWidth: CGFloat = 30
        static let searchRowHeight: CGFloat = 24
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
        static let badgeRingInset: CGFloat = 1
    }
}

private extension NSAppearance {
    var isDark: Bool {
        bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }
}
