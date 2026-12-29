import Foundation

public enum OverlayMode: String, Sendable, Equatable, Codable, CaseIterable {
    case edit
    case calm

    public var name: String {
        switch self {
        case .edit: return "Edit"
        case .calm: return "Calm"
        }
    }
}

public enum OverlaySizePreset: String, Sendable, Equatable, Codable, CaseIterable {
    case small
    case medium
    case large
    case giant

    public var name: String {
        switch self {
        case .small: return "Small"
        case .medium: return "Medium"
        case .large: return "Large"
        case .giant: return "Giant"
        }
    }

    public var editScaleMultiplier: Double {
        switch self {
        case .small: return 0.70
        case .medium: return 1.00
        case .large: return 1.20
        case .giant: return 1.45
        }
    }

    public var calmFontSize: Double {
        switch self {
        case .small: return 26.0
        case .medium: return 34.0
        case .large: return 44.0
        case .giant: return 54.0
        }
    }
}

public struct OverlaySettings: Sendable, Equatable, Codable {
    public var mode: OverlayMode
    public var sizePreset: OverlaySizePreset
    public var opacity: Double
    public var showNextLine: Bool
    public var reduceMotion: Bool
    public var fadeOnHoverEdit: Bool
    public var fadeOnHoverCalm: Bool

    public init(
        mode: OverlayMode = .edit,
        sizePreset: OverlaySizePreset = .medium,
        opacity: Double = 0.24,
        showNextLine: Bool = true,
        reduceMotion: Bool = false,
        fadeOnHoverEdit: Bool = false,
        fadeOnHoverCalm: Bool = true
    ) {
        self.mode = mode
        self.sizePreset = sizePreset
        self.opacity = min(1.0, max(0.1, opacity))
        self.showNextLine = showNextLine
        self.reduceMotion = reduceMotion
        self.fadeOnHoverEdit = fadeOnHoverEdit
        self.fadeOnHoverCalm = fadeOnHoverCalm
    }

    public var effectiveFadeOnHover: Bool {
        get { mode == .edit ? fadeOnHoverEdit : fadeOnHoverCalm }
        set {
            if mode == .edit { fadeOnHoverEdit = newValue }
            else { fadeOnHoverCalm = newValue }
        }
    }
}
