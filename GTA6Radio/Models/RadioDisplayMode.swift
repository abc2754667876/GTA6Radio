import Foundation

enum RadioPlaybackMode: String, CaseIterable, Codable, Identifiable {
    case live = "Live"
    case resume = "Resume"

    var id: String { rawValue }

    var localizedTitle: String {
        switch self {
        case .live: return LocalizationManager.t("同步直播", "Live Broadcast")
        case .resume: return LocalizationManager.t("逐台续播", "Resume Each Station")
        }
    }
}

enum RadioDisplayMode: String, CaseIterable, Codable, Identifiable {
    case gta6Carousel = "GTA VI Carousel"
    case classicWheel = "Classic 360° Wheel"

    var id: String { rawValue }

    var localizedTitle: String {
        switch self {
        case .gta6Carousel: return LocalizationManager.t("GTA VI 横向电台条", "GTA VI Carousel")
        case .classicWheel: return LocalizationManager.t("经典 360° 圆形轮盘", "Classic 360° Wheel")
        }
    }
}

enum RadioTier: String, CaseIterable, Codable, Identifiable {
    case liveRadio = "LIVE RADIO"
    case onDemand = "ON DEMAND"

    var id: String { rawValue }

    var localizedTitle: String {
        switch self {
        case .liveRadio: return LocalizationManager.t("直播电台", "LIVE RADIO")
        case .onDemand: return LocalizationManager.t("播客点播", "ON DEMAND")
        }
    }
}

enum DJCadence: String, CaseIterable, Codable, Identifiable {
    case authentic = "Authentic (Songs + DJ + Ads)"
    case frequent = "Frequent DJ & Commercials"
    case musicOnly = "Music Only"

    var id: String { rawValue }

    var localizedTitle: String {
        switch self {
        case .authentic: return LocalizationManager.t("原版还原（歌曲 + DJ + 广告）", "Authentic (Songs + DJ + Ads)")
        case .frequent: return LocalizationManager.t("高频 DJ 串词与广告", "Frequent DJ & Commercials")
        case .musicOnly: return LocalizationManager.t("纯享音乐", "Music Only")
        }
    }
}

enum SteeringWheelMode: String, CaseIterable, Codable, Identifiable {
    case switchStation = "Switch Radio Station"
    case skipTrack = "Skip Track / Segment"

    var id: String { rawValue }

    var localizedTitle: String {
        switch self {
        case .switchStation: return LocalizationManager.t("切换电台", "Switch Radio Station")
        case .skipTrack: return LocalizationManager.t("切换下一段 / 歌曲", "Skip Track / Segment")
        }
    }
}

enum StationSourceStatus: String, Sendable {
    case localFiles = "Local"
    case cachedOffline = "Cached"
    case remoteStream = "Remote"
    case builtInDemo = "Demo Synth"

    var badgeText: String {
        switch self {
        case .localFiles: return "LOCAL"
        case .cachedOffline: return "CACHED"
        case .remoteStream: return "STREAM"
        case .builtInDemo: return "DEMO"
        }
    }

    var localizedTitle: String {
        switch self {
        case .localFiles: return LocalizationManager.t("本地文件", "Local")
        case .cachedOffline: return LocalizationManager.t("离线缓存", "Cached")
        case .remoteStream: return LocalizationManager.t("在线流媒体", "Remote")
        case .builtInDemo: return LocalizationManager.t("内置合成器", "Demo Synth")
        }
    }

    var localizedBadgeText: String {
        switch self {
        case .localFiles: return LocalizationManager.t("本地", "LOCAL")
        case .cachedOffline: return LocalizationManager.t("缓存", "CACHED")
        case .remoteStream: return LocalizationManager.t("在线", "STREAM")
        case .builtInDemo: return LocalizationManager.t("演示", "DEMO")
        }
    }
}
