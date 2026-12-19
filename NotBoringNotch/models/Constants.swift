//
//  Constants.swift
//  NotBoringNotch
//
//  Created by Richard Kunkli on 2024. 10. 17..
//

import SwiftUI
import Defaults

struct CustomVisualizer: Codable, Hashable, Equatable, Defaults.Serializable {
    let UUID: UUID
    var name: String
    var url: URL
    var speed: CGFloat = 1.0
}

enum CalendarSelectionState: Codable, Defaults.Serializable {
    case all
    case selected(Set<String>)
}

enum HideNotchOption: String, Defaults.Serializable {
    case always
    case nowPlayingOnly
    case never
}

// Define notification names at file scope
extension Notification.Name {
    static let mediaControllerChanged = Notification.Name("mediaControllerChanged")
}

// Media controller types for selection in settings
enum MediaControllerType: String, CaseIterable, Identifiable, Defaults.Serializable, SelfLabeling {
    case nowPlaying = "Now Playing"
    case appleMusic = "Apple Music"
    case spotify = "Spotify"
    case youtubeMusic = "YouTube Music"
    
    var id: String { self.rawValue }
}

// Sneak peek styles for selection in settings
enum SneakPeekStyle: String, CaseIterable, Identifiable, Defaults.Serializable, SelfLabeling {
    case standard = "Default"
    case inline = "Inline"

    var id: String { self.rawValue }
}

enum PerformanceInterval: Double, CaseIterable, Identifiable, Defaults.Serializable {
    case oneSecond = 1
    case twoSeconds = 2
    case fiveSeconds = 5

    var id: Double { rawValue }

    var label: String { String(localized: "\(Int(rawValue)) s") }
}

enum PerformanceMetric: String, CaseIterable, Identifiable, Codable, Hashable, Defaults.Serializable {
    case cpu
    case gpu
    case memory
    case temperature
    case network
    case disk

    var id: String { rawValue }

    /// Localized here rather than at the call site: the notch's cards hand this
    /// string to a plain `Text`, and interpolate it into an accessibility label,
    /// so the text has to be translated before it reaches either.
    var title: String {
        switch self {
        case .cpu: return "CPU"
        case .gpu: return "GPU"
        case .memory: return String(localized: "Memory")
        case .temperature: return String(localized: "Temp")
        case .network: return String(localized: "Network")
        case .disk: return String(localized: "Disk")
        }
    }

    var icon: String {
        switch self {
        case .cpu: return "cpu"
        case .gpu: return "square.stack.3d.up.fill"
        case .memory: return "memorychip"
        case .temperature: return "thermometer"
        case .network: return "network"
        case .disk: return "internaldrive"
        }
    }

    static let defaultOrder: [PerformanceMetric] = [
        .cpu, .gpu, .memory, .temperature, .network, .disk
    ]
}

// Action to perform when Option (⌥) is held while pressing media keys
enum OptionKeyAction: String, CaseIterable, Identifiable, Defaults.Serializable, SelfLabeling {
    case openSettings = "Open System Settings"
    case showHUD = "Show HUD"
    case none = "No Action"

    var id: String { self.rawValue }
}

extension Defaults.Keys {
    // MARK: General
    static let menubarIcon = Key<Bool>("menubarIcon", default: true)
    static let showOnAllDisplays = Key<Bool>("showOnAllDisplays", default: false)
    static let followActiveDisplay = Key<Bool>("followActiveDisplay", default: false)
    static let avoidMenuItems = Key<Bool>("avoidMenuItems", default: false)
    static let openSpeed = Key<Double>("openSpeed", default: 1)
    static let showAdapterPower = Key<Bool>("showAdapterPower", default: true)
    static let weekCalendar = Key<Bool>("weekCalendar", default: false)
    static let weekStart = Key<Int>("weekStart", default: 0)
    static let preferredCamera = Key<String>("preferredCamera", default: "")
    static let mirrorPreview = Key<Bool>("mirrorPreview", default: true)
    static let showSourceIcon = Key<Bool>("showSourceIcon", default: true)
    static let swipeTracks = Key<Bool>("swipeTracks", default: false)
    static let fetchMissingArtwork = Key<Bool>("fetchMissingArtwork", default: false)
    static let automaticallySwitchDisplay = Key<Bool>("automaticallySwitchDisplay", default: true)

    // MARK: Behavior
    static let minimumHoverDuration = Key<TimeInterval>("minimumHoverDuration", default: 0.3)
    static let enableHaptics = Key<Bool>("enableHaptics", default: true)
    static let openNotchOnHover = Key<Bool>("openNotchOnHover", default: true)
    static let extendHoverArea = Key<Bool>("extendHoverArea", default: false)
    static let notchHeightMode = Key<WindowHeightMode>(
        "notchHeightMode",
        default: WindowHeightMode.matchRealNotchSize
    )
    static let nonNotchHeightMode = Key<WindowHeightMode>(
        "nonNotchHeightMode",
        default: WindowHeightMode.matchMenuBar
    )
    static let nonNotchHeight = Key<CGFloat>("nonNotchHeight", default: 32)
    static let notchHeight = Key<CGFloat>("notchHeight", default: 32)
    //static let openLastTabByDefault = Key<Bool>("openLastTabByDefault", default: false)
    static let showOnLockScreen = Key<Bool>("showOnLockScreen", default: false)
    static let hideFromScreenRecording = Key<Bool>("hideFromScreenRecording", default: false)
    
    // MARK: Launcher
    /// Bundle identifiers of the apps the user switched to most recently, newest first.
    static let launcherRecents = Key<[String]>("launcherRecents", default: [])
    /// The height of one row in the launcher, which the icon and the name inside it scale with.
    static let launcherRowHeight = Key<CGFloat>("launcherRowHeight", default: 36)
    /// How many of the recent apps the launcher shows.
    static let launcherRecentsLimit = Key<Int>("launcherRecentsLimit", default: 5)

    // MARK: Appearance
    static let showEmojis = Key<Bool>("showEmojis", default: false)
    //static let alwaysShowTabs = Key<Bool>("alwaysShowTabs", default: true)
    static let showMirror = Key<Bool>("showMirror", default: false)
    static let mirrorShape = Key<MirrorShapeEnum>("mirrorShape", default: MirrorShapeEnum.rectangle)
    static let settingsIconInNotch = Key<Bool>("settingsIconInNotch", default: true)
    static let lightingEffect = Key<Bool>("lightingEffect", default: true)
    static let enableShadow = Key<Bool>("enableShadow", default: true)
    static let cornerRadiusScaling = Key<Bool>("cornerRadiusScaling", default: true)

    // MARK: Liquid Glass
    static let enableLiquidGlass = Key<Bool>("enableLiquidGlass", default: true)
    static let preventAutoClose = Key<Bool>("preventAutoClose", default: false)
    static let glassRefraction = Key<Double>(
        "glassRefraction",
        default: LiquidGlassConfiguration.Recommended.refraction
    )
    static let glassBlur = Key<Double>(
        "glassBlur",
        default: LiquidGlassConfiguration.Recommended.blur
    )
    static let glassDispersion = Key<Double>(
        "glassDispersion",
        default: LiquidGlassConfiguration.Recommended.dispersion
    )
    static let glassLensHeight = Key<Double>(
        "glassLensHeight",
        default: LiquidGlassConfiguration.Recommended.lensHeight
    )
    /// Height where the solid black band gives way to the glass fade, in points.
    static let glassFadeStart = Key<Double>(
        "glassFadeStart",
        default: LiquidGlassConfiguration.Recommended.fadeStart
    )
    /// Opacity the fade ends on at the bottom edge of the open panel.
    static let glassFadeEndOpacity = Key<Double>(
        "glassFadeEndOpacity",
        default: LiquidGlassConfiguration.Recommended.fadeEndOpacity
    )
    static let glassRimTone = Key<LiquidGlassRimTone>(
        "glassRimTone",
        default: LiquidGlassConfiguration.Recommended.rimTone
    )
    static let glassRimIntensity = Key<Double>(
        "glassRimIntensity",
        default: LiquidGlassConfiguration.Recommended.rimIntensity
    )

    static let showNotHumanFace = Key<Bool>("showNotHumanFace", default: false)
    static let showCalendar = Key<Bool>("showCalendar", default: false)
    static let hideCompletedReminders = Key<Bool>("hideCompletedReminders", default: true)
    static let sliderColor = Key<SliderColorEnum>(
        "sliderUseAlbumArtColor",
        default: SliderColorEnum.white
    )
    static let playerColorTinting = Key<Bool>("playerColorTinting", default: true)
    static let useMusicVisualizer = Key<Bool>("useMusicVisualizer", default: true)
    static let customVisualizers = Key<[CustomVisualizer]>("customVisualizers", default: [])
    static let selectedVisualizer = Key<CustomVisualizer?>("selectedVisualizer", default: nil)
    
    // MARK: Gestures
    static let enableGestures = Key<Bool>("enableGestures", default: true)
    static let closeGestureEnabled = Key<Bool>("closeGestureEnabled", default: true)
    static let gestureSensitivity = Key<CGFloat>("gestureSensitivity", default: 200.0)
    
    // MARK: Media playback
    static let coloredSpectrogram = Key<Bool>("coloredSpectrogram", default: true)
    static let enableSneakPeek = Key<Bool>("enableSneakPeek", default: false)
    static let sneakPeekStyles = Key<SneakPeekStyle>("sneakPeekStyles", default: .standard)
    static let waitInterval = Key<Double>("waitInterval", default: 3)
    static let enableLyrics = Key<Bool>("enableLyrics", default: false)
    static let musicControlSlots = Key<[MusicControlButton]>(
        "musicControlSlots",
        default: MusicControlButton.defaultLayout
    )
    static let musicControlSlotLimit = Key<Int>(
        "musicControlSlotLimit",
        default: MusicControlButton.defaultLayout.count
    )
    
    // MARK: Battery
    static let showPowerStatusNotifications = Key<Bool>("showPowerStatusNotifications", default: true)
    static let showBatteryIndicator = Key<Bool>("showBatteryIndicator", default: true)
    static let showBatteryPercentage = Key<Bool>("showBatteryPercentage", default: true)
    static let showPowerStatusIcons = Key<Bool>("showPowerStatusIcons", default: true)
    
    // MARK: HUD
    static let hudReplacement = Key<Bool>("hudReplacement", default: false)
    static let inlineHUD = Key<Bool>("inlineHUD", default: false)
    static let enableGradient = Key<Bool>("enableGradient", default: false)
    static let systemEventIndicatorShadow = Key<Bool>("systemEventIndicatorShadow", default: false)
    static let systemEventIndicatorUseAccent = Key<Bool>("systemEventIndicatorUseAccent", default: false)
    static let showOpenNotchHUD = Key<Bool>("showOpenNotchHUD", default: true)
    static let showOpenNotchHUDPercentage = Key<Bool>("showOpenNotchHUDPercentage", default: true)
    static let showClosedNotchHUDPercentage = Key<Bool>("showClosedNotchHUDPercentage", default: false)
    // Option key modifier behaviour for media keys
    static let optionKeyAction = Key<OptionKeyAction>("optionKeyAction", default: OptionKeyAction.openSettings)
    
    // MARK: Notch Channel
    // Stored under the names the channel shipped with as the Reminder Channel, so an upgrade keeps
    // its port and, more to the point, its token: every client already configured holds that one.
    static let notchChannelEnabled = Key<Bool>("reminderChannelEnabled", default: true)
    static let notchChannelPort = Key<Int>("reminderChannelPort", default: 45999)
    static let notchChannelToken = Key<String>("reminderChannelToken", default: "")
    static let notchChannelKeepsHistory = Key<Bool>("notchChannelKeepsHistory", default: true)
    /// Puts the music ahead of agents that are only working, on the closed notch, instead of
    /// behind. Agents waiting for the user go ahead of the music whatever this says.
    static let musicAheadOfAgents = Key<Bool>("musicAheadOfAgents", default: false)

    // MARK: Shelf
    static let notchShelf = Key<Bool>("boringShelf", default: true)
    static let openShelfByDefault = Key<Bool>("openShelfByDefault", default: true)
    static let quickShareProvider = Key<String>("quickShareProvider", default: QuickShareProvider.defaultProvider.id)
    static let copyOnDrag = Key<Bool>("copyOnDrag", default: false)
    static let autoRemoveShelfItems = Key<Bool>("autoRemoveShelfItems", default: false)
    static let expandedDragDetection = Key<Bool>("expandedDragDetection", default: true)
    
    // MARK: Calendar
    static let calendarSelectionState = Key<CalendarSelectionState>("calendarSelectionState", default: .all)
    static let hideAllDayEvents = Key<Bool>("hideAllDayEvents", default: false)
    static let showFullEventTitles = Key<Bool>("showFullEventTitles", default: false)
    static let autoScrollToNextEvent = Key<Bool>("autoScrollToNextEvent", default: true)
    
    // MARK: Fullscreen Media Detection
    static let hideNotchOption = Key<HideNotchOption>("hideNotchOption", default: .nowPlayingOnly)
    
    // MARK: Media Controller
    static let mediaController = Key<MediaControllerType>("mediaController", default: defaultMediaController)
    
    // MARK: Performance
    static let performanceTabEnabled = Key<Bool>("performanceTabEnabled", default: false)
    static let performanceInterval = Key<PerformanceInterval>(
        "performanceInterval",
        default: .oneSecond
    )
    static let performanceCardOrder = Key<[PerformanceMetric]>(
        "performanceCardOrder",
        default: PerformanceMetric.defaultOrder
    )

    // MARK: Advanced Settings
    static let useCustomAccentColor = Key<Bool>("useCustomAccentColor", default: false)
    static let customAccentColorData = Key<Data?>("customAccentColorData", default: nil)
    // Show or hide the title bar
    static let hideTitleBar = Key<Bool>("hideTitleBar", default: true)
    
    // Helper to determine the default media controller based on NowPlaying deprecation status
    static var defaultMediaController: MediaControllerType {
        if MusicManager.shared.isNowPlayingDeprecated {
            return .appleMusic
        } else {
            return .nowPlaying
        }
    }

    static let didClearLegacyURLCacheV1 = Key<Bool>("didClearLegacyURLCache_v1", default: false)
}
