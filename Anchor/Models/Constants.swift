/*
 * Anchor
 * Derived from Atoll (DynamicIsland), itself derived from boring.notch.
 * Copyright (C) 2024-2026 Atoll Contributors
 *
 * Originally from boring.notch project
 * Modified and adapted for Atoll (DynamicIsland)
 * See NOTICE for details.
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the
 * GNU General Public License for more details.
 *
 * You should have received a copy of the GNU General Public License
 * along with this program. If not, see <https://www.gnu.org/licenses/>.
 */

import SwiftUI
import Combine
import Defaults
import Lottie
import Foundation

private let availableDirectories = FileManager
    .default
    .urls(for: .documentDirectory, in: .userDomainMask)
let documentsDirectory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
let bundleIdentifier = Bundle.main.bundleIdentifier!
let appVersion = "\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "") (\(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""))"

let temporaryDirectory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
let spacing: CGFloat = 16

struct CustomVisualizer: Codable, Hashable, Equatable, Defaults.Serializable {
    let UUID: UUID
    var name: String
    var url: URL
    var speed: CGFloat = 1.0
}

struct CustomAppIcon: Codable, Hashable, Equatable, Defaults.Serializable, Identifiable {
    let id: UUID
    var name: String
    var fileName: String
    var addedAt: Date

    init(id: UUID = UUID(), name: String, fileName: String, addedAt: Date = .now) {
        self.id = id
        self.name = name
        self.fileName = fileName
        self.addedAt = addedAt
    }

    static let iconDirectory: URL = {
        AppSupportDirectory.subdirectory("AppIcons")
    }()

    var fileURL: URL {
        Self.iconDirectory.appendingPathComponent(fileName)
    }
}

// MARK: - Custom Idle Animation Models
struct CustomIdleAnimation: Codable, Hashable, Equatable, Defaults.Serializable, Identifiable {
    let id: UUID
    var name: String
    var source: AnimationSource
    var speed: CGFloat = 1.0
    var isBuiltIn: Bool = false  // Track if it's bundled vs user-added
    
    init(id: UUID = UUID(), name: String, source: AnimationSource, speed: CGFloat = 1.0, isBuiltIn: Bool = false) {
        self.id = id
        self.name = name
        self.source = source
        self.speed = speed
        self.isBuiltIn = isBuiltIn
    }
    
    /// Get the effective transform config (override or default)
    func getTransformConfig() -> AnimationTransformConfig {
        let override = Defaults[.animationTransformOverrides][id.uuidString]
        if let override = override {
            print("📋 [CustomIdleAnimation] Found override for '\(name)': \(override)")
        } else {
            print("📋 [CustomIdleAnimation] No override for '\(name)', using default")
        }
        return override ?? .default
    }
}

struct AnimationTransformConfig: Codable, Hashable, Equatable, Defaults.Serializable {
    var scale: CGFloat = 1.0
    var offsetX: CGFloat = 0
    var offsetY: CGFloat = 0
    var cropWidth: CGFloat = 30
    var cropHeight: CGFloat = 20
    var rotation: CGFloat = 0
    var opacity: CGFloat = 1.0
    var paddingBottom: CGFloat = 0  // Allow adjustment to fill notch from bottom
    var expandWithAnimation: Bool = false  // Whether notch should expand horizontally with animation
    var loopMode: AnimationLoopMode = .loop  // Loop mode for animation
    
    static let `default` = AnimationTransformConfig()
}

enum AnimationLoopMode: String, Codable, CaseIterable {
    case loop = "Loop"
    case playOnce = "Play Once"
    case autoReverse = "Auto Reverse"
    
    var lottieLoopMode: LottieLoopMode {
        switch self {
        case .loop: return .loop
        case .playOnce: return .playOnce
        case .autoReverse: return .autoReverse
        }
    }
}

enum AnimationSource: Codable, Hashable, Equatable {
    case lottieFile(URL)        // Local file (in app support or bundle)
    case lottieURL(URL)         // Remote URL
    
    var displayType: String {
        switch self {
        case .lottieFile: return "Local"
        case .lottieURL: return "Remote"
        }
    }
}

// MARK: - Extension Authorization Models





enum CalendarSelectionState: Codable, Defaults.Serializable {
    case all
    case selected(Set<String>)
}

enum FantasticalViewStyle: String, CaseIterable, Codable, Defaults.Serializable {
    case mini = "mini"
    case calendar = "calendar"
    
    var displayName: String {
        switch self {
        case .mini: return "Mini View"
        case .calendar: return "Full Calendar"
        }
    }
}

enum ThirdPartyCalendarApp: String, CaseIterable, Codable, Defaults.Serializable, Identifiable {
    case fantastical = "fantastical"
    case notionCalendar = "notionCalendar"
    
    var id: String { rawValue }
    
    var displayName: String {
        switch self {
        case .fantastical: return "Fantastical"
        case .notionCalendar: return "Notion Calendar"
        }
    }
    
    /// Bundle identifiers to try when looking up the app icon (first match wins).
    var bundleIdentifiers: [String] {
        switch self {
        case .fantastical: return ["com.flexibits.fantastical2.mac", "com.flexibits.fantastical"]
        case .notionCalendar: return ["com.cron.electron"]
        }
    }
    
    var fallbackIconName: String {
        switch self {
        case .fantastical: return "calendar.badge.clock"
        case .notionCalendar: return "calendar.badge.plus"
        }
    }
    
    var fallbackIconColor: Color {
        switch self {
        case .fantastical: return .red
        case .notionCalendar: return .blue
        }
    }
}

enum ClipboardDisplayMode: String, CaseIterable, Codable, Defaults.Serializable {
    case popover = "popover"     // Traditional popover attached to button
    case panel = "panel"         // Floating panel near notch
    case separateTab = "separateTab" // Separate tab in Dynamic Island
    
    var displayName: String {
        switch self {
        case .popover: return String(localized: "Popover")
        case .panel: return String(localized: "Panel")
        case .separateTab: return String(localized: "Separate Tab")
        }
    }
    
    var description: String {
        switch self {
        case .popover: return "Shows clipboard as a dropdown attached to the clipboard button"
        case .panel: return "Shows clipboard in a floating panel near the notch"
        case .separateTab: return "Shows copied items in a separate tab within the Dynamic Island (merges with Notes if enabled)"
        }
    }
}



enum ThirdPartyDDCProvider: String, CaseIterable, Codable, Defaults.Serializable, Identifiable {
    case betterDisplay
    case lunar

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .betterDisplay:
            return "BetterDisplay"
        case .lunar:
            return "Lunar"
        }
    }
    
    /// Bundle identifiers to try when looking up the app icon.
    var bundleIdentifiers: [String] {
        switch self {
        case .betterDisplay: return ["pro.betterdisplay.BetterDisplay"]
        case .lunar: return ["fyi.lunar.Lunar"]
        }
    }
}

/// Which screen the HUD is drawn on when the caller has no opinion.
enum HUDDisplayPlacement: String, CaseIterable, Defaults.Serializable {
    /// Every screen at once — the original behaviour.
    case allDisplays
    /// The screen the pointer is on.
    case activeDisplay
    /// The screen holding the menu bar.
    case mainDisplay

    var label: String {
        switch self {
        case .allDisplays: return String(localized: "All displays")
        case .activeDisplay: return String(localized: "The display I'm using")
        case .mainDisplay: return String(localized: "Main display only")
        }
    }

    /// Nil means "every screen".
    @MainActor
    var resolvedScreen: NSScreen? {
        switch self {
        case .allDisplays:
            return nil
        case .activeDisplay:
            let mouse = NSEvent.mouseLocation
            return NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        case .mainDisplay:
            return NSScreen.main
        }
    }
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
enum MediaControllerType: String, CaseIterable, Identifiable, Defaults.Serializable {
    case nowPlaying = "Now Playing"
    case appleMusic = "Apple Music"
    case spotify = "Spotify"
    case youtubeMusic = "Youtube Music"
    case amazonMusic = "Amazon Music"
    case cider = "Cider"
    
    var id: String { self.rawValue }
    
    var localizedName: String {
        switch self {
        case .nowPlaying: return String(localized: "Now Playing")
        case .appleMusic: return String(localized: "Apple Music")
        case .spotify: return String(localized: "Spotify")
        case .youtubeMusic: return String(localized: "Youtube Music")
        case .amazonMusic: return String(localized: "Amazon Music")
        case .cider: return String(localized: "Cider")
        }
    }
}

// Sneak peek styles for selection in settings
enum SneakPeekStyle: String, CaseIterable, Identifiable, Defaults.Serializable {
    case standard = "Default"
    case inline = "Inline"
    
    var id: String { self.rawValue }
    
    var localizedName: String {
        switch self {
        case .standard: return String(localized: "Default")
        case .inline: return String(localized: "Inline")
        }
    }
}

enum LogLevel: Int, CaseIterable, Identifiable, Defaults.Serializable {
    case none = 0
    case error = 1
    case warning = 2
    case info = 3
    case debug = 4
    
    var id: Int { self.rawValue }
    
    var displayName: String {
        switch self {
        case .none: return "No Logging"
        case .error: return "Error"
        case .warning: return "Warning"
        case .info: return "Info"
        case .debug: return "Debug"
        }
    }
}

enum CapsLockIndicatorTintMode: String, CaseIterable, Identifiable, Defaults.Serializable {
    case green
    case accent
    case white

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .green:
            return String(localized: "Green")
        case .accent:
            return String(localized: "Accent")
        case .white:
            return String(localized: "White")
        }
    }

    var color: Color {
        switch self {
        case .green:
            return .green
        case .accent:
            return .accentColor
        case .white:
            return .white
        }
    }
}

enum ProgressBarStyle: String, CaseIterable, Identifiable, Defaults.Serializable {
    case hierarchical = "Hierarchical"
    case gradient = "Gradient"
    case segmented = "Segmented"
    
    var id: String { self.rawValue }
}

enum BatteryNotificationStyle: String, CaseIterable, Identifiable, Defaults.Serializable {
    case standard
    case compact

    var id: String { rawValue }

    var title: String {
        switch self {
        case .standard:
            return String(localized: "Standard")
        case .compact:
            return String(localized: "Compact")
        }
    }
}

enum MusicAuxiliaryControl: String, CaseIterable, Identifiable, Defaults.Serializable {
    case shuffle
    case repeatMode
    case mediaOutput
    case lyrics

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .shuffle:
            return "Shuffle"
        case .repeatMode:
            return "Repeat"
        case .mediaOutput:
            return "Media Output"
        case .lyrics:
            return "Lyrics"
        }
    }

    var symbolName: String {
        switch self {
        case .shuffle:
            return "shuffle"
        case .repeatMode:
            return "repeat"
        case .mediaOutput:
            return "laptopcomputer"
        case .lyrics:
            return "quote.bubble"
        }
    }

    static func alternative(
        excluding control: MusicAuxiliaryControl,
        preferring candidate: MusicAuxiliaryControl? = nil
    ) -> MusicAuxiliaryControl {
        if let candidate, candidate != control {
            return candidate
        }

        return allCases.first { $0 != control } ?? .shuffle
    }
}

enum MusicSkipBehavior: String, CaseIterable, Identifiable, Defaults.Serializable {
    case track
    case tenSecond

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .track:
            return String(localized: "Track Skip")
        case .tenSecond:
            return String(localized: "±10 Seconds")
        }
    }

    var description: String {
        switch self {
        case .track:
            return String(localized: "Standard previous/next track controls")
        case .tenSecond:
            return String(localized: "Skip forward or backward by ten seconds")
        }
    }
}

enum TimerIconColorMode: String, CaseIterable, Identifiable, Defaults.Serializable {
    case adaptive = "Adaptive"
    case solid = "Solid"
    
    var id: String { rawValue }
    
    var displayName: String {
        switch self {
        case .adaptive: return String(localized:"Adaptive gradient")
        case .solid: return String(localized:"Solid colour")
        }
    }
}

enum TimerProgressStyle: String, CaseIterable, Identifiable, Defaults.Serializable {
    case bar = "Bar"
    case ring = "Ring"
    
    var id: String { rawValue }
    
    var localizedName: String {
        switch self {
        case .bar: return String(localized:"Bar")
        case .ring: return String(localized:"Ring")
        }
    }
}

enum FocusMonitoringMode: String, CaseIterable, Identifiable, Defaults.Serializable {
    case withoutDevTools = "withoutDevTools"
    case useDevTools = "useDevTools"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .withoutDevTools:
            return "Use without DevTools"
        case .useDevTools:
            return "Use DevTools"
        }
    }
}

enum ReminderPresentationStyle: String, CaseIterable, Identifiable, Defaults.Serializable {
    case ringCountdown = "Ring"
    case digital = "Digital"
    case minutes = "Minutes"

    var id: String { rawValue }

    var displayName: String {
        switch self {
            case .ringCountdown:
                return String(localized: "Ring")
            case .digital:
                return String(localized: "Digital")
            case .minutes:
                return String(localized: "Minutes")
        }
    }
}

struct NoteItem: Codable, Identifiable, Defaults.Serializable, Hashable {
    var id: UUID = UUID()
    var title: String
    var content: String
    var creationDate: Date
    var modificationDate: Date
    var colorIndex: Int // 0: Yellow, 1: Blue, 2: Red, 3: Green
    var isPinned: Bool = false
    var imageFileName: String? = nil // Store filename instead of raw data
    var appleNotesId: String? = nil
    /// A local text edit that has not been safely applied to Apple Notes.
    var pendingAppleNotesEdit: Bool = false
    
    // Internal property for migration
    private enum CodingKeys: String, CodingKey {
        case id, title, content, creationDate, modificationDate, colorIndex, isPinned, imageFileName, imageData, appleNotesId, pendingAppleNotesEdit
    }
    
    init(
        id: UUID = UUID(),
        title: String,
        content: String,
        creationDate: Date,
        modificationDate: Date? = nil,
        colorIndex: Int,
        isPinned: Bool = false,
        imageFileName: String? = nil,
        appleNotesId: String? = nil,
        pendingAppleNotesEdit: Bool = false
    ) {
        self.id = id
        self.title = title
        self.content = content
        self.creationDate = creationDate
        self.modificationDate = modificationDate ?? creationDate
        self.colorIndex = colorIndex
        self.isPinned = isPinned
        self.imageFileName = imageFileName
        self.appleNotesId = appleNotesId
        self.pendingAppleNotesEdit = pendingAppleNotesEdit
    }
    
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        title = try container.decode(String.self, forKey: .title)
        content = try container.decode(String.self, forKey: .content)
        creationDate = try container.decode(Date.self, forKey: .creationDate)
        modificationDate = try container.decodeIfPresent(Date.self, forKey: .modificationDate) ?? creationDate
        colorIndex = try container.decode(Int.self, forKey: .colorIndex)
        isPinned = try container.decode(Bool.self, forKey: .isPinned)
        appleNotesId = try container.decodeIfPresent(String.self, forKey: .appleNotesId)
        pendingAppleNotesEdit = try container.decodeIfPresent(Bool.self, forKey: .pendingAppleNotesEdit) ?? false
        
        // Migration logic: if imageData exists but imageFileName doesn't, save it to disk
        if let data = try container.decodeIfPresent(Data.self, forKey: .imageData) {
            let fileName = "note_image_\(id.uuidString).png"
            let fileURL = NoteItem.noteImageDataDirectory.appendingPathComponent(fileName)
            try? data.write(to: fileURL)
            imageFileName = fileName
        } else {
            imageFileName = try container.decodeIfPresent(String.self, forKey: .imageFileName)
        }
    }
    
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(title, forKey: .title)
        try container.encode(content, forKey: .content)
        try container.encode(creationDate, forKey: .creationDate)
        try container.encode(modificationDate, forKey: .modificationDate)
        try container.encode(colorIndex, forKey: .colorIndex)
        try container.encode(isPinned, forKey: .isPinned)
        try container.encode(imageFileName, forKey: .imageFileName)
        try container.encodeIfPresent(appleNotesId, forKey: .appleNotesId)
        try container.encode(pendingAppleNotesEdit, forKey: .pendingAppleNotesEdit)
    }
    
    static let colors: [Color] = [.yellow, .blue, .red, .green, .purple, .orange]
    
    // Directory for storing note image files
    static let noteImageDataDirectory: URL = {
        let documentsPath = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        let notesDir = documentsPath.appendingPathComponent("NoteImages")
        try? FileManager.default.createDirectory(at: notesDir, withIntermediateDirectories: true)
        return notesDir
    }()
    
    var color: Color {
        if colorIndex >= 0 && colorIndex < NoteItem.colors.count {
            return NoteItem.colors[colorIndex]
        }
        return .yellow
    }
    
    // Helper to get image data from file
    func getImageData() -> Data? {
        guard let fileName = imageFileName else { return nil }
        let fileURL = NoteItem.noteImageDataDirectory.appendingPathComponent(fileName)
        return try? Data(contentsOf: fileURL)
    }
}

enum ColorExtractionMode: String, CaseIterable, Identifiable, Defaults.Serializable {
    case legacy, vibrant
    var id: Self { self }
}

extension Defaults.Keys {
    static let enableDynamicIsland = Key<Bool>("enableDynamicIsland", default: true)
        // MARK: General
    static let updateChannel = Key<UpdateChannel>("updateChannel", default: .stable)
    static let logLevel = Key<LogLevel>("logLevel", default: .none)
    static let menubarIcon = Key<Bool>("menubarIcon", default: true)
    static let showOnAllDisplays = Key<Bool>("showOnAllDisplays", default: false)
    static let automaticallySwitchDisplay = Key<Bool>("automaticallySwitchDisplay", default: true)
    static let hideDynamicIslandFromScreenCapture = Key<Bool>("hideDynamicIslandFromScreenCapture", default: false)
    
        // MARK: Behavior
    static let minimumHoverDuration = Key<TimeInterval>("minimumHoverDuration", default: 0.3)
    static let enableHaptics = Key<Bool>("enableHaptics", default: true)
    static let openNotchOnHover = Key<Bool>("openNotchOnHover", default: true)
	static let extendHoverArea = Key<Bool>("extendHoverArea", default: false)
    static let externalDisplayStyle = Key<ExternalDisplayStyle>(
        "externalDisplayStyle",
        default: .notch
    )
    static let hideNonNotchUntilHover = Key<Bool>("hideNonNotchUntilHover", default: false)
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
    static let openNotchWidth = Key<CGFloat>("openNotchWidth", default: 640)
    static let closedNotchWidth = Key<CGFloat>("closedNotchWidth", default: 150)
    static let customizePhysicalNotchWidth = Key<Bool>("customizePhysicalNotchWidth", default: false)
        //static let openLastTabByDefault = Key<Bool>("openLastTabByDefault", default: false)
    
        // MARK: Appearance
    static let settingsIconInNotch = Key<Bool>("settingsIconInNotch", default: true)
    static let lightingEffect = Key<Bool>("lightingEffect", default: true)
    static let accentColor = Key<Color>("accentColor", default: Color.white)
    static let enableShadow = Key<Bool>("enableShadow", default: true)
    static let cornerRadiusScaling = Key<Bool>("cornerRadiusScaling", default: true)
    static let useModernCloseAnimation = Key<Bool>("useModernCloseAnimation", default: true)
    /// How the notch opens and closes. Read by `AnchorAnimations.animation`.
    static let notchAnimationProfile = Key<NotchAnimationProfile>("notchAnimationProfile", default: .bouncy)
    static let showNotHumanFace = Key<Bool>("showNotHumanFace", default: false)
    static let customIdleAnimations = Key<[CustomIdleAnimation]>("customIdleAnimations", default: [])
    static let selectedIdleAnimation = Key<CustomIdleAnimation?>("selectedIdleAnimation", default: nil)
    static let animationTransformOverrides = Key<[String: AnimationTransformConfig]>("animationTransformOverrides", default: [:])
    static let enableCalendarEvents = Key<Bool>("enableCalendarEvents", default: true)
    static let showCalendar = Key<Bool>("showCalendar", default: true)
    static let hideCompletedReminders = Key<Bool>("hideCompletedReminders", default: true)
    static let hideAllDayEvents = Key<Bool>("hideAllDayEvents", default: false)
    static let sliderColor = Key<SliderColorEnum>(
        "sliderUseAlbumArtColor",
        default: SliderColorEnum.white
    )
    static let playerColorTinting = Key<Bool>("playerColorTinting", default: true)
    static let useMusicVisualizer = Key<Bool>("useMusicVisualizer", default: true)
    static let visualizerBarCount = Key<Int>("visualizerBarCount", default: 4)
    static let enableWaveformScrubber = Key<Bool>("enableWaveformScrubber", default: true)
    static let colorExtractionMode = Key<ColorExtractionMode>("colorExtractionMode", default: .vibrant)
    /// The Settings pane can add and remove these, but nothing renders them
    /// yet — the Lottie visualiser path was never built.
    static let customVisualizers = Key<[CustomVisualizer]>("customVisualizers", default: [])
    static let selectedVisualizer = Key<CustomVisualizer?>("selectedVisualizer", default: nil)
    static let customAppIcons = Key<[CustomAppIcon]>("customAppIcons", default: [])
    static let selectedAppIconID = Key<String?>("selectedAppIconID", default: nil)
    
        // MARK: Gestures
    static let enableGestures = Key<Bool>("enableGestures", default: true)
    static let closeGestureEnabled = Key<Bool>("closeGestureEnabled", default: true)
    static let gestureSensitivity = Key<CGFloat>("gestureSensitivity", default: 200.0)
    static let enableHorizontalMusicGestures = Key<Bool>("enableHorizontalMusicGestures", default: true)
    static let musicGestureBehavior = Key<MusicSkipBehavior>("musicGestureBehavior", default: .track)
    static let reverseSwipeGestures = Key<Bool>("reverseSwipeGestures", default: false)
    static let reverseScrollGestures = Key<Bool>("reverseScrollGestures", default: false)
    
        // MARK: Media playback
    static let coloredSpectrogram = Key<Bool>("coloredSpectrogram", default: true)
    static let enableRealTimeWaveform = Key<Bool>("enableRealTimeWaveform", default: false)
    static let enableSneakPeek = Key<Bool>("enableSneakPeek", default: false)
    static let sneakPeekStyles = Key<SneakPeekStyle>("sneakPeekStyles", default: .standard)
    static let showSneakPeekOnTrackChange = Key<Bool>("showSneakPeekOnTrackChange", default: true)
    static let enableFullscreenMediaDetection = Key<Bool>("enableFullscreenMediaDetection", default: true)
    static let parallaxEffectIntensity = Key<Double>("parallaxEffectIntensity", default: 6.0)
    static let waitInterval = Key<Double>("waitInterval", default: 3)
    static let showShuffleAndRepeat = Key<Bool>("showShuffleAndRepeat", default: true)
    static let showMediaOutputControl = Key<Bool>("showMediaOutputControl", default: true)
    static let musicAuxLeftControl = Key<MusicAuxiliaryControl>("musicAuxLeftControl", default: .shuffle)
    static let musicAuxRightControl = Key<MusicAuxiliaryControl>("musicAuxRightControl", default: .repeatMode)
    static let didMigrateMusicAuxControls = Key<Bool>("didMigrateMusicAuxControls", default: false)
    static let musicControlSlots = Key<[MusicControlButton]>("musicControlSlots", default: MusicControlButton.defaultLayout)
    static let didMigrateMusicControlSlots = Key<Bool>("didMigrateMusicControlSlots", default: false)
    static let musicSkipBehavior = Key<MusicSkipBehavior>("musicSkipBehavior", default: .track)
    static let musicControlWindowEnabled = Key<Bool>("musicControlWindowEnabled", default: false)
    static let enablePlaybackMonitoring = Key<Bool>("enablePlaybackMonitoring", default: true)
    static let showStandardMediaControls = Key<Bool>("showStandardMediaControls", default: true)
    static let autoHideInactiveNotchMediaPlayer = Key<Bool>("autoHideInactiveNotchMediaPlayer", default: true)
    static let cachedMusicLiveActivityPreference = Key<Bool?>("cachedMusicLiveActivityPreference", default: nil)
    static let cachedLockScreenMediaWidgetPreference = Key<Bool?>("cachedLockScreenMediaWidgetPreference", default: nil)
    static let cachedMusicControlWindowPreference = Key<Bool?>("cachedMusicControlWindowPreference", default: nil)
    // Enable lock screen media widget (shows the standalone panel when screen is locked)
    static let enableLockScreenMediaWidget = Key<Bool>("enableLockScreenMediaWidget", default: true)
    static let enableLockScreenWeatherWidget = Key<Bool>("enableLockScreenWeatherWidget", default: true)
    static let enableLockScreenFocusWidget = Key<Bool>("enableLockScreenFocusWidget", default: true)
    static let enableLockScreenReminderWidget = Key<Bool>("enableLockScreenReminderWidget", default: true)
    static let enableLockScreenTimerWidget = Key<Bool>("enableLockScreenTimerWidget", default: true)
    static let lockScreenWeatherRefreshInterval = Key<TimeInterval>("lockScreenWeatherRefreshInterval", default: 30 * 60)
    static let lockScreenWeatherShowsLocation = Key<Bool>("lockScreenWeatherShowsLocation", default: true)
    static let lockScreenWeatherShowsSunrise = Key<Bool>("lockScreenWeatherShowsSunrise", default: true)
    static let lockScreenWeatherWidgetStyle = Key<LockScreenWeatherWidgetStyle>("lockScreenWeatherWidgetStyle", default: .inline)
    static let lockScreenWeatherTemperatureUnit = Key<LockScreenWeatherTemperatureUnit>("lockScreenWeatherTemperatureUnit", default: .celsius)
    static let lockScreenWeatherShowsAQI = Key<Bool>("lockScreenWeatherShowsAQI", default: true)
    static let lockScreenWeatherAQIScale = Key<LockScreenWeatherAirQualityScale>("lockScreenWeatherAQIScale", default: .us)
    static let lockScreenWeatherUsesGaugeTint = Key<Bool>("lockScreenWeatherUsesGaugeTint", default: false)
    static let lockScreenWeatherProviderSource = Key<LockScreenWeatherProviderSource>("lockScreenWeatherProviderSource", default: .openMeteo)
    static let lockScreenWeatherVerticalOffset = Key<Double>("lockScreenWeatherVerticalOffset", default: 0)
    static let lockScreenMusicVerticalOffset = Key<Double>("lockScreenMusicVerticalOffset", default: 0)
    static let lockScreenMusicPanelWidth = Key<Double>("lockScreenMusicPanelWidth", default: 350)
    static let lockScreenMusicAlbumParallaxEnabled = Key<Bool>("lockScreenMusicAlbumParallaxEnabled", default: false)
    static let lockScreenTimerVerticalOffset = Key<Double>("lockScreenTimerVerticalOffset", default: 0)
    static let lockScreenTimerWidgetWidth = Key<Double>("lockScreenTimerWidgetWidth", default: 350)
    static let lockScreenGlassStyle = Key<LockScreenGlassStyle>("lockScreenGlassStyle", default: .liquid)
    static let lockScreenGlassCustomizationMode = Key<LockScreenGlassCustomizationMode>(
        "lockScreenGlassCustomizationMode",
        default: .standard
    )
    static let lockScreenTimerGlassStyle = Key<LockScreenGlassStyle>("lockScreenTimerGlassStyle", default: .frosted)
    static let lockScreenTimerGlassCustomizationMode = Key<LockScreenGlassCustomizationMode>(
        "lockScreenTimerGlassCustomizationMode",
        default: .standard
    )
    static let lockScreenMusicLiquidGlassVariant = Key<LiquidGlassVariant>(
        "lockScreenMusicLiquidGlassVariant",
        default: .defaultVariant
    )
    static let lockScreenTimerLiquidGlassVariant = Key<LiquidGlassVariant>(
        "lockScreenTimerLiquidGlassVariant",
        default: .defaultVariant
    )
    static let lockScreenShowAppIcon = Key<Bool>("lockScreenShowAppIcon", default: false)
    static let lockScreenPanelShowsBorder = Key<Bool>("lockScreenPanelShowsBorder", default: false)
    static let lockScreenMusicUsesEnhancedLiquidBorder = Key<Bool>(
        "lockScreenMusicUsesEnhancedLiquidBorder",
        default: true
    )
    static let lockScreenPanelUsesBlur = Key<Bool>("lockScreenPanelUsesBlur", default: true)
    static let lockScreenMusicMergedAirPlayOutput = Key<Bool>("lockScreenMusicMergedAirPlayOutput", default: true)
    static let lockScreenMusicFullscreenArtworkEnabled = Key<Bool>("lockScreenMusicFullscreenArtworkEnabled", default: true)
    static let lockScreenKeepAlbumArtVisibleDuringFullscreenArtwork = Key<Bool>("lockScreenKeepAlbumArtVisibleDuringFullscreenArtwork", default: false)
    static let lockScreenMusicFullscreenVideoArtwork = Key<Bool>("lockScreenMusicFullscreenVideoArtwork", default: true)
    static let lockScreenUseArtworkLayoutOverFullscreenCanvas = Key<Bool>("lockScreenShowCenteredAlbumArtOverFullscreenCanvas", default: true)
    static let lockScreenTimerWidgetUsesBlur = Key<Bool>("lockScreenTimerWidgetUsesBlur", default: false)
    static let lockScreenReminderChipStyle = Key<LockScreenReminderChipStyle>("lockScreenReminderChipStyle", default: .eventColor)
    static let lockScreenReminderWidgetHorizontalAlignment = Key<String>("lockScreenReminderWidgetHorizontalAlignment", default: "center")
    static let lockScreenReminderWidgetVerticalOffset = Key<Double>("lockScreenReminderWidgetVerticalOffset", default: 0)
    static let lockScreenShowCalendarEvent = Key<Bool>("lockScreenShowCalendarEvent", default: true)
    static let lockScreenCalendarEventLookaheadWindow = Key<String>("lockScreenCalendarEventLookaheadWindow", default: "3h")
    static let lockScreenCalendarSelectionMode = Key<String>("lockScreenCalendarSelectionMode", default: "all")
    static let lockScreenSelectedCalendarIDs = Key<Set<String>>("lockScreenSelectedCalendarIDs", default: [])
    static let lockScreenShowCalendarCountdown = Key<Bool>("lockScreenShowCalendarCountdown", default: true)
    static let lockScreenShowCalendarEventEntireDuration = Key<Bool>("lockScreenShowCalendarEventEntireDuration", default: true)
    static let lockScreenShowCalendarEventAfterStartEnabled = Key<Bool>("lockScreenShowCalendarEventAfterStartEnabled", default: false)
    static let lockScreenShowCalendarEventAfterStartWindow = Key<String>("lockScreenShowCalendarEventAfterStartWindow", default: "5m")
    static let lockScreenShowCalendarTimeRemaining = Key<Bool>("lockScreenShowCalendarTimeRemaining", default: true)
    static let lockScreenShowCalendarStartTimeAfterBegins = Key<Bool>("lockScreenShowCalendarStartTimeAfterBegins", default: true)
    static let lockScreenWeatherWidgetRowOrder = Key<String>("lockScreenWeatherWidgetRowOrder", default: "weather_calendar_focus")
    
    // MARK: Third-party Calendar Integration
    static let enableThirdPartyCalendarApp = Key<Bool>("enableThirdPartyCalendarApp", default: false)
    static let selectedCalendarApp = Key<ThirdPartyCalendarApp>("selectedCalendarApp", default: .fantastical)
    static let fantasticalDefaultView = Key<FantasticalViewStyle>("fantasticalDefaultView", default: .mini)
    
        // MARK: Battery
    static let showPowerStatusNotifications = Key<Bool>("showPowerStatusNotifications", default: true)
    static let showBatteryIndicator = Key<Bool>("showBatteryIndicator", default: BatteryActivityManager.shared.hasBattery())
    static let showBatteryPercentage = Key<Bool>("showBatteryPercentage", default: true)
    static let showBatteryPercentInside = Key<Bool>("showBatteryPercentInside", default: true)
    static let showMinimalisticBatteryIndicator = Key<Bool>("showMinimalisticBatteryIndicator", default: true)
    static let showPowerStatusIcons = Key<Bool>("showPowerStatusIcons", default: true)
    static let playLowBatteryAlertSound = Key<Bool>("playLowBatteryAlertSound", default: true)
    static let showChargingBatteryHUD = Key<Bool>("showChargingBatteryHUD", default: true)
    static let showDisconnectedBatteryHUD = Key<Bool>("showDisconnectedBatteryHUD", default: true)
    static let showLowBatteryHUD = Key<Bool>("showLowBatteryHUD", default: true)
    static let showFullBatteryHUD = Key<Bool>("showFullBatteryHUD", default: true)
    static let chargingBatteryHUDDuration = Key<Int>("chargingBatteryHUDDuration", default: 3)
    static let disconnectedBatteryHUDDuration = Key<Int>("disconnectedBatteryHUDDuration", default: 3)
    static let lowBatteryHUDDuration = Key<Int>("lowBatteryHUDDuration", default: 3)
    static let fullBatteryHUDDuration = Key<Int>("fullBatteryHUDDuration", default: 3)
    static let lowBatteryHUDThreshold = Key<Int>("lowBatteryHUDThreshold", default: 20)
    static let fullBatteryHUDThreshold = Key<Int>("fullBatteryHUDThreshold", default: 100)
    static let lowBatteryHUDStyle = Key<BatteryNotificationStyle>("lowBatteryHUDStyle", default: .standard)
    static let fullBatteryHUDStyle = Key<BatteryNotificationStyle>("fullBatteryHUDStyle", default: .standard)

    static let lockScreenBatteryShowsBatteryGauge = Key<Bool>(
        "lockScreenWeatherShowsBatteryGauge",
        default: BatteryActivityManager.shared.hasBattery()
    )
    static let lockScreenBatteryUsesLaptopSymbol = Key<Bool>("lockScreenWeatherBatteryUsesLaptopSymbol", default: true)
    static let lockScreenBatteryShowsCharging = Key<Bool>("lockScreenWeatherShowsCharging", default: true)
    static let lockScreenBatteryShowsChargingPercentage = Key<Bool>("lockScreenWeatherShowsChargingPercentage", default: true)
    static let lockScreenBatteryShowsBluetooth = Key<Bool>("lockScreenWeatherShowsBluetooth", default: true)
    
        // MARK: Downloads
    static let enableDownloadListener = Key<Bool>("enableDownloadListener", default: true)
    static let selectedDownloadIndicatorStyle = Key<DownloadIndicatorStyle>("selectedDownloadIndicatorStyle", default: DownloadIndicatorStyle.progress)
    static let selectedDownloadIconStyle = Key<DownloadIconStyle>("selectedDownloadIconStyle", default: DownloadIconStyle.onlyAppIcon)
    
        // MARK: HUD
    static let inlineHUD = Key<Bool>("inlineHUD", default: true)
    static let progressBarStyle = Key<ProgressBarStyle>("progressBarStyle", default: .hierarchical)
    // Legacy support - keeping for backward compatibility
    static let enableGradient = Key<Bool>("enableGradient", default: false)
    static let systemEventIndicatorShadow = Key<Bool>("systemEventIndicatorShadow", default: false)
    static let systemEventIndicatorUseAccent = Key<Bool>("systemEventIndicatorUseAccent", default: false)
    static let showProgressPercentages = Key<Bool>("showProgressPercentages", default: true)
    
    
        // MARK: Calendar
    static let calendarSelectionState = Key<CalendarSelectionState>("calendarSelectionState", default: .all)
        static let showFullEventTitles = Key<Bool>("showFullEventTitles", default: false)
        static let autoScrollToNextEvent = Key<Bool>("autoScrollToNextEvent", default: true)
    
    
    static let hideNotchOption = Key<HideNotchOption>("hideNotchOption", default: .nowPlayingOnly)
    
    
    // MARK: Media Controller
    static let mediaController = Key<MediaControllerType>("mediaController", default: defaultMediaController)
    static let spotifySPDCCookie = Key<String>("spotifySPDCCookie", default: "")
    static let spotifyAuthAccessToken = Key<String>("spotifyAuthAccessToken", default: "")
    static let spotifyAuthAccessTokenExpiration = Key<Double>("spotifyAuthAccessTokenExpiration", default: 0)
    static let spotifyAuthLastValidatedAt = Key<Double>("spotifyAuthLastValidatedAt", default: 0)
    
    // MARK: Bluetooth Audio Devices
    static let showBluetoothDeviceConnections = Key<Bool>("showBluetoothDeviceConnections", default: true)
    static let useColorCodedBatteryDisplay = Key<Bool>("useColorCodedBatteryDisplay", default: true)
    static let useColorCodedVolumeDisplay = Key<Bool>("useColorCodedVolumeDisplay", default: true)
    static let useSmoothColorGradient = Key<Bool>("useSmoothColorGradient", default: true)
    static let useCircularBluetoothBatteryIndicator = Key<Bool>("useCircularBluetoothBatteryIndicator", default: true)
    static let showBluetoothBatteryPercentageText = Key<Bool>("showBluetoothBatteryPercentageText", default: false)
    static let showBluetoothDeviceNameMarquee = Key<Bool>("showBluetoothDeviceNameMarquee", default: false)
    static let useBluetoothHUD3DIcon = Key<Bool>("useBluetoothHUD3DIcon", default: true)
    // Default off: same reason as mirrorSystemTimer — detecting listening-mode
    // changes requires a persistent `/usr/bin/log stream` child process.
    static let showAirPodsListeningModeChanges = Key<Bool>("showAirPodsListeningModeChanges", default: false)
    
    // MARK: Stats Feature
    
    // MARK: Terminal Feature
    static let enableTerminalFeature = Key<Bool>("enableTerminalFeature", default: false)
    static let terminalShellPath = Key<String>("terminalShellPath", default: "/bin/zsh")
    static let terminalFontFamily = Key<String>("terminalFontFamily", default: "")
    static let terminalFontSize = Key<Double>("terminalFontSize", default: 12.0)
    static let terminalOpacity = Key<Double>("terminalOpacity", default: 1.0)
    static let terminalMaxHeightFraction = Key<Double>("terminalMaxHeightFraction", default: 0.4)
    static let terminalCursorStyle = Key<String>("terminalCursorStyle", default: "blinkBlock")
    static let terminalScrollbackLines = Key<Int>("terminalScrollbackLines", default: 1000)
    static let terminalOptionAsMeta = Key<Bool>("terminalOptionAsMeta", default: true)
    static let terminalMouseReporting = Key<Bool>("terminalMouseReporting", default: true)
    static let terminalBoldAsBright = Key<Bool>("terminalBoldAsBright", default: true)
    static let terminalBackgroundColor = Key<Color>("terminalBackgroundColor", default: .black)
    static let terminalForegroundColor = Key<Color>("terminalForegroundColor", default: .white)
    static let terminalCursorColor = Key<Color>("terminalCursorColor", default: Color(.selectedControlColor))
    static let terminalStickyMode = Key<Bool>("terminalStickyMode", default: false)
    
    // MARK: Timer Feature
    static let enableTimerFeature = Key<Bool>("enableTimerFeature", default: true)
    static let timerDisplayMode = Key<TimerDisplayMode>("timerDisplayMode", default: .tab)
    static let timerPresets = Key<[TimerPreset]>("timerPresets", default: TimerPreset.defaultPresets)
    static let showTimerPresetsInNotchTab = Key<Bool>("showTimerPresetsInNotchTab", default: true)
    static let timerIconColorMode = Key<TimerIconColorMode>("timerIconColorMode", default: .adaptive)
    static let timerSolidColor = Key<Color>("timerSolidColor", default: .blue)
    static let timerShowsCountdown = Key<Bool>("timerShowsCountdown", default: true)
    static let timerShowsLabel = Key<Bool>("timerShowsLabel", default: false)
    static let timerShowsProgress = Key<Bool>("timerShowsProgress", default: true)
    static let timerProgressStyle = Key<TimerProgressStyle>("timerProgressStyle", default: .bar)
    // Default off: mirroring the system timer runs a persistent
    // `/usr/bin/log stream` child process, which keeps logd filtering the
    // unified log for as long as Atoll is running. Opt in from Settings.
    static let mirrorSystemTimer = Key<Bool>("mirrorSystemTimer", default: false)
    static let timerInputStyle = Key<TimerInputStyle>("timerInputStyle", default: .manual)
    
    
    // MARK: Reminder Live Activity
    static let enableReminderLiveActivity = Key<Bool>("enableReminderLiveActivity", default: true)
    static let reminderPresentationStyle = Key<ReminderPresentationStyle>("reminderPresentationStyle", default: .ringCountdown)
    static let reminderLeadTime = Key<Int>("reminderLeadTime", default: 5)
    static let reminderSneakPeekDuration = Key<Double>("reminderSneakPeekDuration", default: 5)
    static let timerControlWindowEnabled = Key<Bool>("timerControlWindowEnabled", default: true)
    
    // MARK: ColorPicker Feature
    static let enableColorPickerFeature = Key<Bool>("enableColorPickerFeature", default: true)
    /// Which of `PickedColor.allFormats` is written to the clipboard, by name.
    static let colorPickerFormat = Key<String>("colorPickerFormat", default: "HEX")
    
    // MARK: Clipboard Feature
    static let enableClipboardManager = Key<Bool>("enableClipboardManager", default: true)

    // MARK: - Dictation
    /// Push-to-talk dictation using Apple's on-device SpeechAnalyzer.
    static let enableDictation = Key<Bool>("enableDictation", default: true)
    /// Show the live transcript in the notch while dictating.
    static let showDictationLiveActivity = Key<Bool>("showDictationLiveActivity", default: true)
    /// Paste the transcript into the focused app. When off, it is only copied
    /// to the clipboard — useful if you would rather not grant Accessibility.
    static let dictationAutoPaste = Key<Bool>("dictationAutoPaste", default: true)
    /// Play the system tink when a dictation starts and ends.
    static let dictationFeedbackSound = Key<Bool>("dictationFeedbackSound", default: false)
    /// Collapse runs of whitespace and trim the transcript before inserting.
    static let dictationTidyWhitespace = Key<Bool>("dictationTidyWhitespace", default: true)

    // MARK: - Claude usage
    /// Watch `~/.claude/projects` for the usage-limit banner Claude Code writes
    /// into its transcripts, and count down to the reset in the notch.
    static let claudeUsageWatchEnabled = Key<Bool>("claudeUsageWatchEnabled", default: true)
    /// Relaunch the most recently halted session when the window reopens.
    /// Only ever one session — resuming the whole queue at once would re-exhaust
    /// the fresh window within minutes.
    static let codexPhoneLastScheduled = Key<Double>("codexPhoneLastScheduled", default: 0)
    static let codexUsageWatchEnabled = Key<Bool>("codexUsageWatchEnabled", default: true)
    static let codexUsageAutoResume = Key<Bool>("codexUsageAutoResume", default: true)
    static let claudeUsageAutoResume = Key<Bool>("claudeUsageAutoResume", default: true)
    /// Prompt handed to `claude -r <session> -p "…"` on auto-resume.
    static let claudeUsageResumePrompt = Key<String>("claudeUsageResumePrompt", default: "continue")
    /// ntfy server used for the scheduled phone push.
    static let claudeUsageNtfyServer = Key<String>("claudeUsageNtfyServer", default: "https://ntfy.sh")
    /// Show the limit and reset alerts in the notch.
    static let claudeUsageNotifyOnMac = Key<Bool>("claudeUsageNotifyOnMac", default: true)
    // The ntfy TOPIC is deliberately NOT a Defaults key. The topic name *is* the
    // credential — anyone who knows it can read and publish to it — and Defaults
    // lands in a world-readable plist under ~/Library/Preferences. It lives in
    // the Keychain, via `ClaudeUsageKeychain`. Do not add it here.

    // MARK: - Launcher
    /// Spotlight-style application launcher panel.
    static let enableLauncher = Key<Bool>("enableLauncher", default: true)
    static let launcherUsesCommandSpace = Key<Bool>("launcherUsesCommandSpace", default: true)
    /// Frecency bookkeeping, keyed by app bundle path.
    static let launcherFrecencyScores = Key<[String: Double]>("launcherFrecencyScores", default: [:])
    static let launcherLastLaunched = Key<[String: Date]>("launcherLastLaunched", default: [:])
    /// Show the Launchpad-style grid when the search field is empty.
    /// When off, an empty query shows a compact most-used list instead.
    static let launcherShowGridWhenEmpty = Key<Bool>("launcherShowGridWhenEmpty", default: true)
    static let launcherGridColumns = Key<Int>("launcherGridColumns", default: 7)
    static let launcherGridRows = Key<Int>("launcherGridRows", default: 4)
    /// Evaluate arithmetic typed into the search field.
    static let launcherEnableCalculator = Key<Bool>("launcherEnableCalculator", default: true)
    /// Show each result's containing folder under its name.
    static let launcherShowPaths = Key<Bool>("launcherShowPaths", default: true)

    /// Which view the launcher shows for an empty vs a typed query.
    static let launcherLayoutMode = Key<LauncherLayoutMode>("launcherLayoutMode", default: .gridWhenEmpty)
    /// Page dots, a scroll bar, or both, under the grid.
    static let launcherNavigationStyle = Key<LauncherNavigationStyle>("launcherNavigationStyle", default: .pages)
    /// Grid order.
    static let launcherSortMode = Key<LauncherSortMode>("launcherSortMode", default: .custom)
    /// The user's own app order, by app id, for `LauncherSortMode.custom`.
    static let launcherCustomOrder = Key<[String]>("launcherCustomOrder", default: [])
    /// Folder name -> app ids. Folders are shown first in the grid.
    static let launcherFolders = Key<[String: [String]]>("launcherFolders", default: [:])
    /// Reopen the launcher within this many seconds and the previous search is
    /// still there. Zero disables it, so the field is always empty.
    static let launcherRecallSeconds = Key<Double>("launcherRecallSeconds", default: 5)
    /// Fill the screen with a blurred backdrop rather than floating a panel.
    static let launcherFullScreen = Key<Bool>("launcherFullScreen", default: true)
    /// Presentation style of the launcher window: Fullscreen Launchpad vs Floaty Panel.
    static let launcherPresentationMode = Key<LauncherPresentationMode>("launcherPresentationMode", default: .fullscreen)
    /// Background aesthetic: blurred active wallpaper vs frosted glass material.
    static let launcherBackgroundStyle = Key<LauncherBackgroundStyle>("launcherBackgroundStyle", default: .openWindows)
    /// Screen corner hover trigger to open the launcher.
    static let launcherHotCorner = Key<LauncherHotCorner>("launcherHotCorner", default: .none)
    /// Show automatic category library page before user grid.
    static let launcherShowCategoryPage = Key<Bool>("launcherShowCategoryPage", default: true)
    static let launcherStartsOnCategories = Key<Bool>("launcherStartsOnCategories", default: true)
    /// Cards enabled in the launcher widget shelf.
    static let launcherShowClockWidget = Key<Bool>("launcherShowClockWidget", default: false)
    static let launcherShowWeatherWidget = Key<Bool>("launcherShowWeatherWidget", default: false)
    static let launcherShowVinylWidget = Key<Bool>("launcherShowVinylWidget", default: false)
    static let launcherShowCalendarWidget = Key<Bool>("launcherShowCalendarWidget", default: false)
    static let launcherShowRemindersWidget = Key<Bool>("launcherShowRemindersWidget", default: false)
    static let playerLayouts = Key<PlayerLayouts>("anchorCadencePlayerLayouts", default: .defaults)
    static let anchorCadenceLayoutsImported = Key<Bool>(
        "anchorCadenceLayoutsImported", default: false)
    static let enablePlayerWidget = Key<Bool>("anchorCadenceDesktopPlayerEnabled", default: false)
    static let playerWidth = Key<Double>("anchorCadencePlayerWidth", default: 320)
    static let playerWindowLevel = Key<PlayerWindowLevel>(
        "anchorCadencePlayerWindowLevel", default: .normal)
    static let playerTintsWithAlbum = Key<Bool>("anchorCadencePlayerTintsWithAlbum", default: true)
    static let playerBackgroundOpacity = Key<Double>(
        "anchorCadencePlayerBackgroundOpacity", default: 1)
    static let hoverGrowsWidget = Key<Bool>("anchorCadenceHoverGrowsWidget", default: true)
    static let playerFollowsSpaces = Key<Bool>("anchorCadencePlayerFollowsSpaces", default: false)
    static let playerUsesGlass = Key<Bool>("anchorCadencePlayerUsesGlass", default: true)
    static let lockFullBackground = Key<LockFullBackground>(
        "anchorCadenceFullBackground", default: .blurredArtwork)
    static let useCadenceLockLayouts = Key<Bool>("anchorCadenceLockLayouts", default: true)
    static let launcherWidgetSize = Key<LauncherPlayerWidget.Size>(
        "anchorCadenceLauncherWidgetSize", default: .regular)
    static let launcherAlwaysShowsControls = Key<Bool>(
        "anchorCadenceLauncherAlwaysShowsControls", default: false)
    static let volumeControlsApp = Key<Bool>("anchorCadenceVolumeControlsApp", default: false)
    static let playerHeightBudget = Key<Double>("anchorCadencePlayerHeightBudget", default: 0)
    static let clipboardHistorySize = Key<Int>("clipboardHistorySize", default: 100)
    static let clipboardRetentionDays = Key<Int>("clipboardRetentionDays", default: 0)
    static let clipboardIgnoredApps = Key<[String]>("clipboardIgnoredApps", default: [])
    static let clipboardSkipSensitive = Key<Bool>("clipboardSkipSensitive", default: true)
    static let showClipboardIcon = Key<Bool>("showClipboardIcon", default: true)
    static let clipboardDisplayMode = Key<ClipboardDisplayMode>("clipboardDisplayMode", default: .panel)
    

    
    // MARK: Keyboard Shortcuts
    static let enableShortcuts = Key<Bool>("enableShortcuts", default: true)
    
    // MARK: System HUD Feature
    /// Drag on a HUD to set the value it is showing.
    ///
    /// Volume and brightness only — the other sneak-peek types are
    /// notifications rather than controls, so there is nothing to set.
    static let enableHUDDrag = Key<Bool>("enableHUDDrag", default: false)

    static let enableSystemHUD = Key<Bool>("enableSystemHUD", default: true)
    static let enableVolumeHUD = Key<Bool>("enableVolumeHUD", default: true)
    static let enableBrightnessHUD = Key<Bool>("enableBrightnessHUD", default: true)
    /// Drive brightness from plain F1/F2 keypresses.
    ///
    /// Many third-party keyboards send F1/F2 as ordinary function keys (HID
    /// keyboard page 0x07, usages 0x3A/0x3B) rather than as the media keys
    /// macOS turns into `NX_KEYTYPE_BRIGHTNESS_*`. Measured on a Keychron C1
    /// here: the keys arrive as plain F1/F2 and macOS emits no media-key event
    /// at all, so the media-key tap — Anchor's and any other app's — never
    /// sees them and brightness cannot respond.
    ///
    /// Off by default because it takes F1/F2 away from every other app (F1 is
    /// Help in many of them), which is only worth doing for someone whose
    /// keyboard leaves those keys inert anyway.
    static let treatFunctionKeysAsBrightness = Key<Bool>("treatFunctionKeysAsBrightness", default: false)
    /// Treat plain F10/F11/F12 as mute / volume down / volume up.
    ///
    /// The sibling of `treatFunctionKeysAsBrightness`, and needed for the same
    /// reason: a keyboard that sends plain function keys rather than
    /// NX_SYSDEFINED media keys never reaches the interceptor's media-key path,
    /// so macOS handles the key itself and draws its own volume HUD. That is
    /// the "external keyboard shows the system HUD" report.
    static let treatFunctionKeysAsVolume = Key<Bool>("treatFunctionKeysAsVolume", default: false)
    static let enableKeyboardBacklightHUD = Key<Bool>("enableKeyboardBacklightHUD", default: true)
    static let playVolumeChangeFeedback = Key<Bool>("playVolumeChangeFeedback", default: false)

    // Step sizes for hardware media keys (percent of full range, 1-25)
    static let volumeStepPercent = Key<Int>("volumeStepPercent", default: 6)
    static let volumeFineStepPercent = Key<Int>("volumeFineStepPercent", default: 2)
    static let brightnessStepPercent = Key<Int>("brightnessStepPercent", default: 6)
    static let brightnessFineStepPercent = Key<Int>("brightnessFineStepPercent", default: 2)
    
    // MARK: Custom OSD Window Feature
    static let enableCustomOSD = Key<Bool>("enableCustomOSD", default: false)
    static let enableVerticalHUD = Key<Bool>("enableVerticalHUD", default: false)
    static let enableCircularHUD = Key<Bool>("enableCircularHUD", default: false)
    static let verticalHUDPosition = Key<String>("verticalHUDPosition", default: "right") // "left" or "right"
    
    // Vertical HUD Customization
    static let verticalHUDShowValue = Key<Bool>("verticalHUDShowValue", default: true)
    static let verticalHUDInteractive = Key<Bool>("verticalHUDInteractive", default: true)
    static let verticalHUDHeight = Key<CGFloat>("verticalHUDHeight", default: 160)
    static let verticalHUDWidth = Key<CGFloat>("verticalHUDWidth", default: 36)
    static let verticalHUDPadding = Key<CGFloat>("verticalHUDPadding", default: 24)
    static let verticalHUDUseAccentColor = Key<Bool>("verticalHUDUseAccentColor", default: false)
    static let verticalHUDMaterial = Key<OSDMaterial>("verticalHUDMaterial", default: .frosted)
    static let verticalHUDLiquidGlassCustomizationMode = Key<LockScreenGlassCustomizationMode>(
        "verticalHUDLiquidGlassCustomizationMode",
        default: .standard
    )
    static let verticalHUDLiquidGlassVariant = Key<LiquidGlassVariant>(
        "verticalHUDLiquidGlassVariant",
        default: .defaultVariant
    )
    
    // Circular HUD Customization
    static let circularHUDShowValue = Key<Bool>("circularHUDShowValue", default: true)
    static let circularHUDSize = Key<CGFloat>("circularHUDSize", default: 65)
    static let circularHUDStrokeWidth = Key<CGFloat>("circularHUDStrokeWidth", default: 4)
    static let circularHUDUseAccentColor = Key<Bool>("circularHUDUseAccentColor", default: true)

    // MARK: Third-Party DDC Integration
    static let enableThirdPartyDDCIntegration = Key<Bool>("enableThirdPartyDDCIntegration", default: false)
    static let thirdPartyDDCProvider = Key<ThirdPartyDDCProvider>("thirdPartyDDCProvider", default: .betterDisplay)
    static let enableExternalVolumeControlListener = Key<Bool>("enableExternalVolumeControlListener", default: false)
    static let didMigrateThirdPartyDDCIntegration = Key<Bool>("didMigrateThirdPartyDDCIntegration", default: false)

    // Legacy keys retained for migration/backward compatibility
    static let enableBetterDisplayIntegration = Key<Bool>("enableBetterDisplayIntegration", default: false)
    static let enableLunarIntegration = Key<Bool>("enableLunarIntegration", default: false)
    
    static let enableOSDVolume = Key<Bool>("enableOSDVolume", default: true)
    static let enableOSDBrightness = Key<Bool>("enableOSDBrightness", default: true)
    static let enableOSDKeyboardBacklight = Key<Bool>("enableOSDKeyboardBacklight", default: true)
    static let osdMaterial = Key<OSDMaterial>("osdMaterial", default: .frosted)
    static let osdLiquidGlassCustomizationMode = Key<LockScreenGlassCustomizationMode>(
        "osdLiquidGlassCustomizationMode",
        default: .standard
    )
    static let osdLiquidGlassVariant = Key<LiquidGlassVariant>(
        "osdLiquidGlassVariant",
        default: .defaultVariant
    )
    static let osdIconColorStyle = Key<OSDIconColorStyle>("osdIconColorStyle", default: .white)
    
    // MARK: Screen Recording Detection Feature
    static let enableScreenRecordingDetection = Key<Bool>("enableScreenRecordingDetection", default: true)
    static let showRecordingIndicator = Key<Bool>("showRecordingIndicator", default: true)
    // Polling removed - now uses event-driven private API detection (CGSIsScreenWatcherPresent)

    // MARK: Focus / Do Not Disturb Detection
    static let enableDoNotDisturbDetection = Key<Bool>("enableDoNotDisturbDetection", default: true)
    static let focusMonitoringMode = Key<FocusMonitoringMode>("focusMonitoringMode", default: .withoutDevTools)
    static let showDoNotDisturbIndicator = Key<Bool>("showDoNotDisturbIndicator", default: true)
    static let showDoNotDisturbLabel = Key<Bool>("showDoNotDisturbLabel", default: true)
    static let focusIndicatorNonPersistent = Key<Bool>("focusIndicatorNonPersistent", default: false)
    
    // MARK: Privacy Indicators (Camera & Microphone Detection)
    static let enableCameraDetection = Key<Bool>("enableCameraDetection", default: true)
    static let enableMicrophoneDetection = Key<Bool>("enableMicrophoneDetection", default: true)
    
    // MARK: Lock Screen Features
    static let enableLockScreenLiveActivity = Key<Bool>("enableLockScreenLiveActivity", default: true)
    static let enableLockSounds = Key<Bool>("enableLockSounds", default: true)
    
    // MARK: Caps Lock Indicator
    static let enableCapsLockIndicator = Key<Bool>("enableCapsLockIndicator", default: true)
    static let capsLockIndicatorUseGreenColor = Key<Bool>("capsLockIndicatorUseGreenColor", default: false) // Legacy toggle
    static let capsLockIndicatorTintMode = Key<CapsLockIndicatorTintMode>("capsLockIndicatorTintMode", default: .white)
    static let didMigrateCapsLockTintMode = Key<Bool>("didMigrateCapsLockTintMode", default: false)
    static let showCapsLockLabel = Key<Bool>("showCapsLockLabel", default: false)
    
    // MARK: ImageService
    static let didClearLegacyURLCacheV1 = Key<Bool>("didClearLegacyURLCacheV1", default: false)
    
    // MARK: Minimalistic UI Mode
    static let enableMinimalisticUI = Key<Bool>("enableMinimalisticUI", default: false)
    
    // MARK: Lyrics Feature
    static let enableLyrics = Key<Bool>("enableLyrics", default: false)
    /// How many lyric lines the notch shows at once. Zero means "as many as
    /// fit", which is what it did before this was a setting.
    static let lyricsVisibleLines = Key<Int>("lyricsVisibleLines", default: 0)
    /// Seconds to lead the lyrics by. Positive shows each line earlier.
    ///
    /// A player reports where its decoder is, which is ahead of what has reached
    /// the speakers, and that report itself arrives late; how much differs by app
    /// and by output device, so this is adjustable rather than a fixed constant.
    /// The default is a small lead measured against Spotify on built-in output.
    static let lyricsOffsetSeconds = Key<Double>("lyricsOffsetSeconds", default: 0.2)

    /// Show a translation beneath each lyric line, on device.
    static let lyricsTranslationEnabled = Key<Bool>("lyricsTranslationEnabled", default: false)

    // MARK: - Eye break (20-20-20)
    /// Per-app mute in the media controls.
    static let enablePerAppAudio = Key<Bool>("enablePerAppAudio", default: false)

    /// Mirror macOS notifications into the notch. Needs Full Disk Access.
    static let enableNotificationMirroring = Key<Bool>("enableNotificationMirroring", default: false)

    /// Require Touch ID before revealing clipboard history.
    static let requireBiometricForClipboard = Key<Bool>("requireBiometricForClipboard", default: false)

    /// Require Touch ID before revealing notes.
    static let requireBiometricForNotes = Key<Bool>("requireBiometricForNotes", default: false)

    /// How long an unlock lasts before the prompt returns, in seconds.
    static let biometricGraceSeconds = Key<Int>("biometricGraceSeconds", default: 300)

    /// Record battery level over the last 24 hours.
    static let enableBatteryHistory = Key<Bool>("enableBatteryHistory", default: false)

    /// Show which desktop you are on in the notch.
    static let showSpaceIndicator = Key<Bool>("showSpaceIndicator", default: false)
    /// Count fullscreen apps as desktops in the space indicator.
    ///
    /// Off by default: a fullscreen app occupies its own Space, so counting
    /// them makes the number jump the moment you fullscreen something, which
    /// is not what anyone means by "desktop 3".
    static let countFullscreenSpaces = Key<Bool>("countFullscreenSpaces", default: false)

    // MARK: - Window snapping
    /// Drag a window to a screen edge to tile it. Needs Accessibility, which
    /// dictation already requires.
    static let enableSnapZones = Key<Bool>("enableSnapZones", default: false)

    // MARK: - System stats
    static let enableSystemStats = Key<Bool>("enableSystemStats", default: true)
    /// Seconds between samples while a stats view is on screen.
    static let statsRefreshSeconds = Key<Double>("statsRefreshSeconds", default: 2.0)

    /// Master switch for the native file shelf.
    static let enableShelfFeature = Key<Bool>("enableShelfFeature", default: true)
    /// Show the file shelf among the notch tabs.
    static let enableShelf = Key<Bool>("enableShelf", default: false)
    static let eyeBreakEnabled = Key<Bool>("eyeBreakEnabled", default: false)
    /// Minutes of screen time between breaks.
    static let eyeBreakWorkMinutes = Key<Int>("eyeBreakWorkMinutes", default: 20)
    /// Seconds to look away for.
    static let eyeBreakRestSeconds = Key<Int>("eyeBreakRestSeconds", default: 20)
    static let showLiveCanvasInDynamicIsland = Key<Bool>("showLiveCanvasInDynamicIsland", default: false)
    
    // MARK: Notes Feature
    static let enableNotes = Key<Bool>("enableNotes", default: false)
    static let enableNotePinning = Key<Bool>("enableNotePinning", default: true)
    static let enableNoteSearch = Key<Bool>("enableNoteSearch", default: false)
    static let enableNoteColorFiltering = Key<Bool>("enableNoteColorFiltering", default: false)
    static let enableCreateFromClipboard = Key<Bool>("enableCreateFromClipboard", default: true)
    static let enableNoteCharCount = Key<Bool>("enableNoteCharCount", default: true)
    static let savedNotes = Key<[NoteItem]>("savedNotes", default: [])
    /// Linked notes explicitly removed on this Mac while Notes sync was off.
    static let locallyRemovedAppleNoteIDs = Key<Set<String>>("locallyRemovedAppleNoteIDs", default: [])
    static let enableAppleNotesSync = Key<Bool>("enableAppleNotesSync", default: false)
    static let appleNotesLastSyncDate = Key<Date?>("appleNotesLastSyncDate", default: nil)
    
    // Helper to determine the default media controller based on macOS version
    static var defaultMediaController: MediaControllerType {
        if #available(macOS 15.4, *) {
            return .appleMusic
        } else {
            return .nowPlaying
        }
    }
    
    // Migration helper to convert from legacy enableGradient Boolean to new ProgressBarStyle enum
    static func migrateProgressBarStyle() {
        // Check if migration is needed by seeing if the old Boolean was set to gradient
        let wasGradientEnabled = Defaults[.enableGradient]
        
        // Only migrate if we're still using the default hierarchical value but gradient was enabled
        if wasGradientEnabled && Defaults[.progressBarStyle] == .hierarchical {
            Defaults[.progressBarStyle] = .gradient
        }
    }

    static func migrateMusicAuxControls() {
        if Defaults[.didMigrateMusicAuxControls] == false {
            if Defaults[.showMediaOutputControl] {
                Defaults[.musicAuxRightControl] = .mediaOutput
            }

            Defaults[.didMigrateMusicAuxControls] = true
        }

        normalizeMusicAuxControls()
    }

    static func migrateCapsLockTintMode() {
        guard Defaults[.didMigrateCapsLockTintMode] == false else { return }

        let legacyGreen = Defaults[.capsLockIndicatorUseGreenColor]
        Defaults[.capsLockIndicatorTintMode] = legacyGreen ? .green : .white
        Defaults[.didMigrateCapsLockTintMode] = true
    }

    static func migrateMusicControlSlots() {
        guard Defaults[.didMigrateMusicControlSlots] == false else { return }

        let allowMediaOutput = Defaults[.showMediaOutputControl]
        let baseLayout: [MusicControlButton]

        if Defaults[.showShuffleAndRepeat] {
            var slots = MusicControlButton.defaultLayout
            let left = MusicControlButton(auxiliaryControl: Defaults[.musicAuxLeftControl])
            let right = MusicControlButton(auxiliaryControl: Defaults[.musicAuxRightControl])
            slots[0] = left
            slots[4] = right
            baseLayout = slots
        } else {
            baseLayout = MusicControlButton.minimalLayout
        }

        Defaults[.musicControlSlots] = baseLayout.normalized(allowingMediaOutput: allowMediaOutput)
        Defaults[.didMigrateMusicControlSlots] = true
    }

    static func migrateThirdPartyDDCIntegration() {
        if Defaults[.didMigrateThirdPartyDDCIntegration] == false {
            let legacyBetterDisplayEnabled = Defaults[.enableBetterDisplayIntegration]
            let legacyLunarEnabled = Defaults[.enableLunarIntegration]

            if legacyBetterDisplayEnabled || legacyLunarEnabled {
                Defaults[.enableThirdPartyDDCIntegration] = true
                Defaults[.thirdPartyDDCProvider] = (legacyLunarEnabled && !legacyBetterDisplayEnabled) ? .lunar : .betterDisplay
            }

            Defaults[.didMigrateThirdPartyDDCIntegration] = true
        }

        syncLegacyThirdPartyDDCKeys()
    }

    static func syncLegacyThirdPartyDDCKeys() {
        let isIntegrationEnabled = Defaults[.enableThirdPartyDDCIntegration]
        let selectedProvider = Defaults[.thirdPartyDDCProvider]
        Defaults[.enableBetterDisplayIntegration] = isIntegrationEnabled && selectedProvider == .betterDisplay
        Defaults[.enableLunarIntegration] = isIntegrationEnabled && selectedProvider == .lunar
    }

    private static func normalizeMusicAuxControls() {
        guard Defaults[.musicAuxLeftControl] == Defaults[.musicAuxRightControl] else { return }

        let current = Defaults[.musicAuxLeftControl]
        let fallback = MusicAuxiliaryControl.alternative(excluding: current)
        Defaults[.musicAuxRightControl] = fallback
    }
    static let showSongMetadataInClosedNotch = Key<Bool>("showSongMetadataInClosedNotch", default: false)


    // MARK: To-do list
    /// Adds the To-Do tab. Off by default like every other optional tab.
    static let enableTodoFeature = Key<Bool>("enableTodoFeature", default: false)
    static let todoRemindersSyncEnabled = Key<Bool>("todoRemindersSyncEnabled", default: false)
    static let todoRemindersListID = Key<String>("todoRemindersListID", default: "")
    static let savedTodos = Key<[TodoItem]>("savedTodos", default: [])
    static let todoSortOrder = Key<TodoSortOrder>("todoSortOrder", default: .manual)
    static let todoSortInverted = Key<Bool>("todoSortInverted", default: false)
    static let todoSecondarySortOrder = Key<TodoSecondarySortOrder>("todoSecondarySortOrder", default: .none)
    static let todoSecondarySortInverted = Key<Bool>("todoSecondarySortInverted", default: false)
    /// Show ticked items under a divider rather than hiding them outright.
    static let todoShowCompleted = Key<Bool>("todoShowCompleted", default: true)

    // MARK: Daily git commit
    static let gitDailyCommitEnabled = Key<Bool>("gitDailyCommitEnabled", default: false)
    /// Absolute paths to work trees. Empty means the feature does nothing.
    static let gitDailyCommitRepos = Key<[String]>("gitDailyCommitRepos", default: [])
    /// 21:07 rather than 21:00 — a round minute is where every other scheduled
    /// job on the machine already is.
    static let gitDailyCommitHour = Key<Int>("gitDailyCommitHour", default: 21)
    static let gitDailyCommitMinute = Key<Int>("gitDailyCommitMinute", default: 7)
    /// `{date}` and `{time}` are substituted. No co-author trailer, ever.
    static let gitDailyCommitMessage = Key<String>(
        "gitDailyCommitMessage", default: "chore: daily checkpoint {date}")
    /// Stage and commit real working-tree changes as well.
    ///
    /// Off by design. `git add -A` running unattended will eventually sweep in
    /// a half-finished edit or a secret, with nobody at the keyboard.
    static let gitDailyCommitStageChanges = Key<Bool>("gitDailyCommitStageChanges", default: false)
    /// Push after committing.
    ///
    /// Off by design, and it should stay a deliberate choice: committing is
    /// local and reversible, pushing is neither.
    static let gitDailyCommitPush = Key<Bool>("gitDailyCommitPush", default: false)
    static let gitDailyCommitLastRun = Key<Date?>("gitDailyCommitLastRun", default: nil)
    /// Pick each commit's message from a pool instead of using the template.
    static let gitDailyCommitRandomMessage = Key<Bool>("gitDailyCommitRandomMessage", default: false)
    /// Fire at an unpredictable time inside a window rather than a fixed one.
    static let gitDailyCommitRandomTime = Key<Bool>("gitDailyCommitRandomTime", default: false)
    /// Earliest and latest hour a randomised commit may land on.
    static let gitDailyCommitWindowStartHour = Key<Int>("gitDailyCommitWindowStartHour", default: 9)
    static let gitDailyCommitWindowEndHour = Key<Int>("gitDailyCommitWindowEndHour", default: 22)
    /// How many commits to make per day. Spread across the window when
    /// randomised, otherwise a few minutes apart from the scheduled time.
    static let gitDailyCommitCount = Key<Int>("gitDailyCommitCount", default: 1)
    static let gitDailyCommitRandomCount = Key<Bool>("gitDailyCommitRandomCount", default: false)
    static let gitDailyCommitMinimumCount = Key<Int>("gitDailyCommitMinimumCount", default: 1)
    static let gitDailyCommitMaximumCount = Key<Int>("gitDailyCommitMaximumCount", default: 3)
    /// Stable per-install seed, used to keep a day's random target consistent across launches.
    static let gitDailyCommitCountSeed = Key<Int>("gitDailyCommitCountSeed", default: 0)
    /// How many of today's commits have already been made — reset each day.
    static let gitDailyCommitDoneToday = Key<Int>("gitDailyCommitDoneToday", default: 0)

    // MARK: App switcher (ring)
    /// Option-Tab opens a ring of running apps. Costs one NSWorkspace
    /// notification while enabled and nothing at all while the ring is closed.
    static let enableAppSwitcher = Key<Bool>("enableAppSwitcher", default: true)
    static let appSwitcherUsesCommandTab = Key<Bool>("appSwitcherUsesCommandTab", default: true)
    static let appSwitcherRingDiameter = Key<Double>("appSwitcherRingDiameter", default: 420)

    // MARK: Menu bar shrinker
    /// Adds a divider to the menu bar; items dragged to its left hide.
    /// Strip tracking parameters from links as they are copied.
    /// Invert the mouse wheel's vertical direction. Trackpads are untouched —
    /// macOS's natural scrolling already governs those.
    /// Expand typed abbreviations into longer text.
    /// Filter duplicate keystrokes from a worn keyboard.
    /// Bring the window under the pointer forward after it settles.
    static let enableFocusFollowsMouse = Key<Bool>("enableFocusFollowsMouse", default: false)
    /// How long the pointer must rest before raising. Below ~150ms a pointer
    /// merely crossing the screen raises whatever it passes over.
    static let focusFollowsMouseDelayMs = Key<Int>("focusFollowsMouseDelayMs", default: 300)
    static let enableKeyDebounce = Key<Bool>("enableKeyDebounce", default: false)
    /// Presses of the same key closer together than this are treated as bounce.
    /// Capped low deliberately — too high and it eats deliberate double-taps.
    static let keyDebounceMilliseconds = Key<Int>("keyDebounceMilliseconds", default: 25)

    // MARK: Audio device tools

    /// UID of the input device to hold as the system default.
    ///
    /// A UID rather than an `AudioDeviceID`: IDs are assigned per boot and per
    /// connection, so a stored ID points at a different device — or nothing —
    /// after a reconnect, which is exactly when this feature has to work.
    /// Empty means the feature is off.
    static let pinnedInputDeviceUID = Key<String>("pinnedInputDeviceUID", default: "")
    /// Show the notch mic HUD when every microphone is muted or unmuted.
    ///
    /// Mic only, deliberately. `InlineHUD` derives its label from the
    /// sneak-peek *type*, so it cannot display an arbitrary output-device name,
    /// and a new type would render blank while still winning the branch.
    static let enableAudioDeviceHUD = Key<Bool>("enableAudioDeviceHUD", default: true)

    // MARK: App lifecycle

    /// Quit an app when its last window closes.
    ///
    /// Off by default and deliberately so: it terminates other people's apps,
    /// which is the most destructive thing in this codebase short of the
    /// uninstaller. Every guard in `QuitOnCloseDecision` exists because the
    /// failure mode is someone losing unsaved work.
    static let enableQuitOnLastWindowClose = Key<Bool>("enableQuitOnLastWindowClose", default: false)
    /// Bundle ids the user never wants quit automatically.
    static let quitOnCloseExcludedApps = Key<[String]>("quitOnCloseExcludedApps", default: [])
    /// Close Music/TV/Podcasts when they launch themselves.
    static let blockMediaAppAutoLaunch = Key<Bool>("blockMediaAppAutoLaunch", default: false)

    // MARK: System alerts

    /// Warn when the battery drops below `batteryAlertPercent`.
    static let enableBatteryAlert = Key<Bool>("enableBatteryAlert", default: false)
    static let batteryAlertPercent = Key<Int>("batteryAlertPercent", default: 20)
    /// Warn when the startup disk is more than `diskAlertPercent` full.
    static let enableDiskAlert = Key<Bool>("enableDiskAlert", default: false)
    static let diskAlertPercent = Key<Int>("diskAlertPercent", default: 90)
    /// Warn when CPU stays above `cpuAlertPercent` for five minutes.
    static let enableCPUAlert = Key<Bool>("enableCPUAlert", default: false)
    static let cpuAlertPercent = Key<Int>("cpuAlertPercent", default: 85)

    // MARK: Menu bar readout

    /// Live readouts in the menu bar. Each holds the shared stats sampler open
    /// while visible, so all three off means nothing is sampled.
    static let menuBarShowCPU = Key<Bool>("menuBarShowCPU", default: false)
    static let menuBarShowMemory = Key<Bool>("menuBarShowMemory", default: false)
    static let menuBarShowNetwork = Key<Bool>("menuBarShowNetwork", default: false)

    // MARK: Disk image installer

    /// Offer to copy an app to /Applications when a disk image is mounted.
    /// The offer is a confirmation dialog — nothing is ever copied unprompted.
    static let enableDiskImageInstaller = Key<Bool>("enableDiskImageInstaller", default: false)

    /// Show Apple Shortcuts in the launcher (⌥Space).
    static let enableShortcutsLauncher = Key<Bool>("enableShortcutsLauncher", default: false)

    // MARK: Camera mirror

    /// Live camera preview in the notch.
    ///
    /// Restored 2026-09-01 at the user's request, having been removed earlier
    /// at the user's request. `ENABLE_RESOURCE_ACCESS_CAMERA` went back to YES
    /// in both build configurations and the privacy test was reversed rather
    /// than deleted — see `test_camera_access_is_declared_consistently`.
    static let enableCameraMirror = Key<Bool>("enableCameraMirror", default: false)
    /// `uniqueID` of the camera to use. Empty means the first one found.
    static let cameraMirrorDeviceID = Key<String>("cameraMirrorDeviceID", default: "")
    /// Flip the preview horizontally, so it behaves like a mirror.
    static let cameraMirrorFlipped = Key<Bool>("cameraMirrorFlipped", default: true)

    // MARK: Gemini assistant

    /// The Gemini assistant tab in the notch.
    ///
    /// The API **key** is not here — it lives in the Keychain
    /// (`com.arronlingham.Anchor.gemini` / `apiKey`), because `Defaults` is a
    /// world-readable plist and the key is billable. Only non-secret settings
    /// belong in this file.
    static let enableAIAssistant = Key<Bool>("enableAIAssistant", default: false)
    /// Which shape the per-app volume control takes. See `PerAppVolumeMode`.
    static let perAppVolumeMode = Key<PerAppVolumeMode>("perAppVolumeMode", default: .presets)
    /// Show the per-app volume control at all. EQ and output routing stay
    /// available with it off, for anyone who only wants those.
    static let showPerAppVolumeControl = Key<Bool>("showPerAppVolumeControl", default: true)

    static let aiProvider = Key<AIProvider>("aiProvider", default: .gemini)
    /// Default model.
    ///
    /// This was `gemini-2.0-flash`, which the API no longer serves for this
    /// account — the assistant failed with a model error and the picker, being
    /// a hardcoded list, offered nothing better. The picker now enumerates live
    /// via ListModels; this is only the value before the first fetch answers.
    static let aiModel = Key<String>("aiModel", default: "gemini-3.6-flash")
    /// How many prior turns to send. More context costs more per request.
    static let aiHistoryTurns = Key<Int>("aiHistoryTurns", default: 20)
    static let aiRememberConversation = Key<Bool>("aiRememberConversation", default: true)
    /// The stored conversation, as JSON. The user's own words, not a secret.
    static let aiHistory = Key<String>("aiHistory", default: "")
    static let aiSystemInstruction = Key<String>(
        "aiSystemInstruction",
        default: "You are a concise assistant embedded in a macOS menu bar app. Keep answers short unless asked for detail.")








    static let enableTextSnippets = Key<Bool>("enableTextSnippets", default: false)
    /// The user's snippets.
    static let textSnippets = Key<[TextSnippet]>("textSnippets", default: [])
    static let invertScrollVertical = Key<Bool>("invertScrollVertical", default: false)
    /// Invert the mouse wheel's horizontal direction, independently of vertical.
    static let invertScrollHorizontal = Key<Bool>("invertScrollHorizontal", default: false)
    /// Map mouse buttons 3 and 4 to Back and Forward (⌘[ / ⌘]).
    static let mouseSideButtonNavigation = Key<Bool>("mouseSideButtonNavigation", default: false)
    static let autoCleanCopiedURLs = Key<Bool>("autoCleanCopiedURLs", default: false)
    /// Empty the system pasteboard a while after a copy.
    static let autoClearClipboardEnabled = Key<Bool>("autoClearClipboardEnabled", default: false)
    /// How long to wait before clearing. Floored at 5s in the manager.
    static let autoClearClipboardSeconds = Key<Int>("autoClearClipboardSeconds", default: 90)
    /// Also empty the pasteboard on sleep, display sleep and screen lock.
    static let autoClearClipboardOnLock = Key<Bool>("autoClearClipboardOnLock", default: false)
    static let enableMenuBarShrink = Key<Bool>("enableMenuBarShrink", default: false)
    /// Re-hide this many seconds after revealing. 0 keeps it open until clicked.
    static let menuBarAutoHideSeconds = Key<Int>("menuBarAutoHideSeconds", default: 0)
    /// A second divider whose left-hand items never show.
    static let menuBarAlwaysHiddenSection = Key<Bool>("menuBarAlwaysHiddenSection", default: false)
    /// Expand by hovering the chevron rather than clicking it.
    static let menuBarExpandOnHover = Key<Bool>("menuBarExpandOnHover", default: false)

    // MARK: Notch behaviour
    /// Keeps the notch open until it is unpinned, instead of closing on
    /// hover-out, a click elsewhere, or typing.
    static let notchPinnedOpen = Key<Bool>("notchPinnedOpen", default: false)
    /// Pins the notch window above everything on displays without a real notch,
    /// so the pill is visible on an external monitor rather than sitting behind
    /// whatever window is in front.
    static let alwaysShowOnExternalDisplays = Key<Bool>("alwaysShowOnExternalDisplays", default: false)

    // MARK: HUD placement
    /// Which display the volume / brightness HUD appears on.
    static let hudDisplayPlacement = Key<HUDDisplayPlacement>("hudDisplayPlacement", default: .allDisplays)

    // MARK: Vinyl widget
    /// A spinning record on the desktop showing what is playing.
    static let enableVinylWidget = Key<Bool>("enableVinylWidget", default: false)
    static let vinylWidgetSize = Key<VinylWidgetSize>("vinylWidgetSize", default: .regular)
    /// Vertical (record above the text) or horizontal (record beside it).
    static let vinylOrientation = Key<VinylOrientation>("vinylOrientation", default: .portrait)
    static let vinylWindowLevel = Key<VinylWindowLevel>("vinylWindowLevel", default: .desktop)
    static let vinylShowStylus = Key<Bool>("vinylShowStylus", default: true)
    static let vinylShowProgress = Key<Bool>("vinylShowProgress", default: true)
    /// Ring around the record, or a bar with elapsed and remaining times.
    static let vinylProgressStyle = Key<VinylProgressStyle>("vinylProgressStyle", default: .bar)
    static let vinylShowTitle = Key<Bool>("vinylShowTitle", default: true)
    static let vinylUseAlbumColor = Key<Bool>("vinylUseAlbumColor", default: true)
    static let vinylBackgroundOpacity = Key<Double>("vinylBackgroundOpacity", default: 0)

    // MARK: Per-app volume
    /// Gain per bundle identifier, 1 meaning untouched. Keyed by bundle id
    /// rather than PID so it survives the app being relaunched.
    /// Volume, mute and EQ per bundle identifier. Keyed that way rather than by
    /// PID so it survives the app being relaunched.
    static let perAppAudioStates = Key<[String: PerAppAudioState]>("perAppAudioStates", default: [:])
}

/// Adapts the persisted preference to the native Shelf's lazy runtime.
enum NativeShelfPreference {
    static var isEnabled: Bool { Defaults[.enableShelfFeature] }

    static var changes: AnyPublisher<Bool, Never> {
        Defaults.publisher(.enableShelfFeature, options: [])
            .map(\.newValue)
            .removeDuplicates()
            .eraseToAnyPublisher()
    }
}
