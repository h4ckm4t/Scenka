import Foundation

/// Where a scene comes from: the menu and the library group scenes by it, so
/// ten videos from YouTube end up in one submenu instead of the main menu.
public enum SceneCategory: String, CaseIterable, Sendable, Hashable {
    /// Drawn in code: Metal shaders and web pages (Matrix, Soft Motion…).
    case animations
    /// Apple's aerial films.
    case apple
    /// Videos imported from YouTube.
    case youtube
    /// Live streams (YouTube Live, webcams).
    case live
    /// Videos imported from the user's own files.
    case files
    /// Videos from other sites yt-dlp knows (Vimeo, Dailymotion…).
    case online
    /// Shaders from Shadertoy (or pasted GLSL).
    case shaders
    /// Videos downloaded from wallpaper sites (MoeWalls, MotionBGs).
    case sites
    /// Free stock videos from Pixabay.
    case pixabay

    public var title: String {
        switch self {
        case .animations: return "Animacje"
        case .apple: return "Filmy Apple"
        case .youtube: return "YouTube"
        case .live: return "Na żywo"
        case .files: return "Moje filmy"
        case .online: return "Filmy z sieci"
        case .shaders: return "Shadery"
        case .sites: return "Tapety ze stron"
        case .pixabay: return "Pixabay"
        }
    }

    /// SF Symbol for the menu and the library sidebar.
    public var symbol: String {
        switch self {
        case .animations: return "sparkles"
        case .apple: return "mountain.2"
        case .youtube: return "play.rectangle"
        case .live: return "antenna.radiowaves.left.and.right"
        case .files: return "film"
        case .online: return "globe"
        case .shaders: return "wand.and.stars"
        case .sites: return "photo.on.rectangle.angled"
        case .pixabay: return "leaf"
        }
    }

    /// Categories the user fills with their own scenes.
    public var isUserContent: Bool {
        switch self {
        case .animations, .apple: return false
        case .youtube, .live, .files, .online, .shaders, .sites, .pixabay: return true
        }
    }
}

extension ScenePackage {
    public var category: SceneCategory {
        switch manifest.kind {
        case .stream:
            guard !manifest.isLiveStream else { return .live }
            return manifest.source?.type == "youtube" ? .youtube : .online
        case .metal, .web:
            return manifest.source?.type == "shadertoy" ? .shaders : .animations
        case .video:
            switch manifest.source?.type {
            case "aerial": return .apple
            case "youtube": return .youtube
            case nil, "file", "bundled": return .files
            case let type where WallpaperSite.site(id: type) != nil: return .sites
            case Pixabay.sourceType: return .pixabay
            default: return .online
            }
        }
    }
}
