import Foundation

/// Which scene and preset is playing (on every display or on one).
public struct SceneSelection: Codable, Hashable, Sendable {
    public var sceneID: String
    public var presetID: String?
    public var overrides: [String: ParamValue]?

    public init(sceneID: String, presetID: String? = nil, overrides: [String: ParamValue]? = nil) {
        self.sceneID = sceneID
        self.presetID = presetID
        self.overrides = overrides
    }
}

/// When the wallpaper pauses to save energy.
public struct EnergySettings: Codable, Hashable, Sendable {
    public var pauseOnBattery = false
    public var pauseOnLowPower = true
    public var pauseOnThermalPressure = true
    /// Pause when nothing of the desktop is visible (full-screen app, windows covering it).
    public var pauseWhenHidden = true
    /// 30 fps on battery for scenes drawn in code.
    public var reduceFPSOnBattery = true
    /// Keep playing while the screen is locked, e.g. when the Mac is used through
    /// remote Screen Sharing with the local screen hidden behind a curtain.
    public var playWhenLocked = false

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = EnergySettings()
        pauseOnBattery = try c.decodeIfPresent(Bool.self, forKey: .pauseOnBattery) ?? d.pauseOnBattery
        pauseOnLowPower = try c.decodeIfPresent(Bool.self, forKey: .pauseOnLowPower) ?? d.pauseOnLowPower
        pauseOnThermalPressure = try c.decodeIfPresent(Bool.self, forKey: .pauseOnThermalPressure) ?? d.pauseOnThermalPressure
        pauseWhenHidden = try c.decodeIfPresent(Bool.self, forKey: .pauseWhenHidden) ?? d.pauseWhenHidden
        reduceFPSOnBattery = try c.decodeIfPresent(Bool.self, forKey: .reduceFPSOnBattery) ?? d.reduceFPSOnBattery
        playWhenLocked = try c.decodeIfPresent(Bool.self, forKey: .playWhenLocked) ?? d.playWhenLocked
    }
}

/// Clock, date and weather drawn over the wallpaper (under the desktop icons).
public struct OverlaySettings: Codable, Hashable, Sendable {
    public enum Position: String, Codable, CaseIterable, Sendable {
        case bottomLeft, topLeft, topCenter, topRight, bottomRight
    }

    /// `scene`: Matrix-like on Matrix scenes (their colour, monospaced, glowing),
    /// like the lock screen clock elsewhere.
    public enum Style: String, Codable, CaseIterable, Sendable {
        case scene, matrix, system
    }

    public var clock = true
    /// Needs the Mac's location (asked once); data from Open-Meteo.
    public var weather = false
    public var position: Position = .bottomLeft
    public var style: Style = .scene

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = OverlaySettings()
        clock = (try? c.decodeIfPresent(Bool.self, forKey: .clock)) ?? d.clock
        weather = (try? c.decodeIfPresent(Bool.self, forKey: .weather)) ?? d.weather
        position = (try? c.decodeIfPresent(Position.self, forKey: .position)) ?? d.position
        style = (try? c.decodeIfPresent(Style.self, forKey: .style)) ?? d.style
    }
}

/// Dimming and blur of one scene on the desktop (not on the lock screen).
public struct SceneEffects: Codable, Hashable, Sendable {
    /// Black over the scene, 0…0.8.
    public var dim: Double = 0
    /// Blur strength, 0…1 (the radius follows the screen size).
    public var blur: Double = 0

    public static let maxDim = 0.8

    public init(dim: Double = 0, blur: Double = 0) {
        self.dim = dim
        self.blur = blur
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        dim = (try? c.decodeIfPresent(Double.self, forKey: .dim)) ?? 0
        blur = (try? c.decodeIfPresent(Double.self, forKey: .blur)) ?? 0
        self = clamped
    }

    /// Values inside their ranges.
    public var clamped: SceneEffects {
        SceneEffects(dim: min(Self.maxDim, max(0, dim.isFinite ? dim : 0)),
                     blur: min(1, max(0, blur.isFinite ? blur : 0)))
    }

    public var isNone: Bool { dim < 0.005 && blur < 0.005 }
}

/// The app settings, saved to `config.json`.
public struct AppConfig: Codable, Sendable {
    /// Scene on every display that has no scene of its own.
    public var defaultSelection = SceneSelection(sceneID: "matrix-metal", presetID: "classic")
    /// A display's own scene, keyed by the display UUID.
    public var perDisplay: [String: SceneSelection] = [:]
    public var userPaused = false
    /// The user's own picture fit for a scene (menu › Dopasowanie obrazu), by scene id.
    public var fitOverrides: [String: SceneFit] = [:]
    public var energy = EnergySettings()
    /// Frame rate for scenes drawn in code (30 or 60).
    public var smoothFPS = 60
    /// Record the animation on the desktop (Metal) into a video loop, so the
    /// lock screen and the screen saver can show it too.
    public var recordForLockScreen = true
    /// Size limit of the copies of videos played from the network, in GB.
    public var streamCacheGB: Double = 20
    public var overlay = OverlaySettings()
    /// Dimming and blur per scene card (an animation preset, an Apple film, a video),
    /// keyed by `WallpaperEngine.effectsKey`.
    public var effects: [String: SceneEffects] = [:]
    /// Animations drawn in code react to the cursor over the desktop.
    public var cursorInteraction = true

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AppConfig()
        defaultSelection = try c.decodeIfPresent(SceneSelection.self, forKey: .defaultSelection) ?? d.defaultSelection
        perDisplay = try c.decodeIfPresent([String: SceneSelection].self, forKey: .perDisplay) ?? d.perDisplay
        userPaused = try c.decodeIfPresent(Bool.self, forKey: .userPaused) ?? d.userPaused
        energy = try c.decodeIfPresent(EnergySettings.self, forKey: .energy) ?? d.energy
        smoothFPS = try c.decodeIfPresent(Int.self, forKey: .smoothFPS) ?? d.smoothFPS
        fitOverrides = (try? c.decodeIfPresent([String: SceneFit].self, forKey: .fitOverrides)) ?? d.fitOverrides
        recordForLockScreen = try c.decodeIfPresent(Bool.self, forKey: .recordForLockScreen) ?? d.recordForLockScreen
        streamCacheGB = try c.decodeIfPresent(Double.self, forKey: .streamCacheGB) ?? d.streamCacheGB
        overlay = (try? c.decodeIfPresent(OverlaySettings.self, forKey: .overlay)) ?? d.overlay
        effects = (try? c.decodeIfPresent([String: SceneEffects].self, forKey: .effects)) ?? d.effects
        cursorInteraction = (try? c.decodeIfPresent(Bool.self, forKey: .cursorInteraction)) ?? d.cursorInteraction
    }

    public static func load() -> AppConfig {
        guard let data = try? Data(contentsOf: Paths.configFile),
              let config = try? JSONDecoder().decode(AppConfig.self, from: data) else {
            return AppConfig()
        }
        return config
    }

    public func save() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(self) else { return }
        try? data.write(to: Paths.configFile, options: .atomic)
    }
}
