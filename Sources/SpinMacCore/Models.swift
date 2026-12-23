import CoreGraphics
import Foundation

/// Display or trackpad rotation angle in degrees, aligned with macOS CoreGraphics / MonitorPanel convention.
public enum SpinAngle: Int32, CaseIterable, Codable, Sendable, Identifiable {
    case deg0 = 0
    case deg90 = 90
    case deg180 = 180
    case deg270 = 270

    public var id: Int32 { rawValue }

    public var label: String {
        "\(rawValue)°"
    }

    public var isPortrait: Bool {
        self == .deg90 || self == .deg270
    }

    /// Physical clockwise visual rotation in degrees per Apple `CGDisplayRotation` convention.
    public var visualRotationDegrees: Double {
        switch self {
        case .deg0: return 0
        case .deg90: return 90
        case .deg180: return 180
        case .deg270: return -90
        }
    }

    /// Clockwise arrow angle on a flat laptop chassis pointing toward the physical edge that becomes visual TOP.
    /// Aligned 1:1 with Apple `CGDisplayRotation` + `kIOScaleRotate*` (`90°` -> left edge `-90°`, `270°` -> right edge `+90°`).
    public var contentTopDegrees: Double {
        switch self {
        case .deg0: return 0
        case .deg90: return -90
        case .deg180: return 180
        case .deg270: return 90
        }
    }

    public static func from(degrees: Double) -> SpinAngle {
        let normalized = ((Int(degrees.rounded()) % 360) + 360) % 360
        return SpinAngle(rawValue: Int32(normalized)) ?? .deg0
    }
}

/// Controls how trackpad orientation relates to display orientation.
public enum TrackpadMode: String, CaseIterable, Codable, Sendable, Identifiable {
    /// Trackpad automatically follows the selected display's rotation (with built-in isolation).
    case linked
    /// Trackpad uses its own independent angle, completely decoupled from display rotation.
    case independent
    /// Trackpad rotation disabled (0° pass-through, event taps suspended).
    case off

    public var id: String { rawValue }
}

/// Filters which physical trackpad devices SpinMac remaps. External mice are never remapped.
public enum TrackpadScope: String, CaseIterable, Codable, Sendable, Identifiable {
    case builtInOnly
    case allTrackpads
    case externalOnly

    public var id: String { rawValue }

    public func matches(isBuiltIn: Bool) -> Bool {
        switch self {
        case .builtInOnly: return isBuiltIn
        case .allTrackpads: return true
        case .externalOnly: return !isBuiltIn
        }
    }
}

/// In-app language preference (supports instant switching without relaunching).
public enum AppLanguage: String, CaseIterable, Codable, Sendable, Identifiable {
    case system
    case en
    case zhHans = "zh-Hans"

    public var id: String { rawValue }
}

/// Pure display descriptor emitted by DisplayEngine (presentation names are localized in SpinMacApp).
public struct DisplayDescriptor: Identifiable, Equatable, Sendable {
    public static let builtInPersistentKey = "builtin"

    public let id: CGDirectDisplayID
    /// Stable hardware identifier (`"builtin"` for MacBook panel, hardware UUID / EDID tuple for external monitors).
    public let persistentKey: String
    public let rawName: String?
    public let isBuiltIn: Bool
    public let isMain: Bool
    public let canChangeOrientation: Bool
    public var currentAngle: SpinAngle
    public let bounds: CGRect

    public init(
        id: CGDirectDisplayID,
        persistentKey: String? = nil,
        rawName: String?,
        isBuiltIn: Bool,
        isMain: Bool = false,
        canChangeOrientation: Bool,
        currentAngle: SpinAngle,
        bounds: CGRect
    ) {
        self.id = id
        self.persistentKey = persistentKey ?? (isBuiltIn ? Self.builtInPersistentKey : "ext-\(id)")
        self.rawName = rawName
        self.isBuiltIn = isBuiltIn
        self.isMain = isMain
        self.canChangeOrientation = canChangeOrientation
        self.currentAngle = currentAngle
        self.bounds = bounds
    }
}

/// Binds a 10-second safety rollback transaction to a specific physical display so switching the
/// inspected target display mid-countdown never reverts or recenters onto the wrong monitor.
public struct PendingRevertState: Equatable, Sendable {
    public let displayID: CGDirectDisplayID
    public let persistentKey: String
    public let previousAngle: SpinAngle
    public let newAngle: SpinAngle

    public init(
        displayID: CGDirectDisplayID,
        persistentKey: String,
        previousAngle: SpinAngle,
        newAngle: SpinAngle
    ) {
        self.displayID = displayID
        self.persistentKey = persistentKey
        self.previousAngle = previousAngle
        self.newAngle = newAngle
    }

    /// Resolves the live runtime `CGDirectDisplayID` if the target display is still online.
    public func resolvedOnlineDisplayID(in displays: [DisplayDescriptor]) -> CGDirectDisplayID? {
        if displays.contains(where: { $0.id == displayID }) {
            return displayID
        }
        return displays.first(where: { $0.persistentKey == persistentKey })?.id
    }
}

/// Pure configuration state consumed by TrackpadEngine.
public struct TrackpadConfig: Codable, Equatable, Sendable {
    public var enabled: Bool = true
    public var angle: SpinAngle = .deg0
    public var scope: TrackpadScope = .builtInOnly
    public var remapPointer: Bool = true
    public var remapScroll: Bool = true
    public var remapPageSwipes: Bool = true
    public var remapDockSwipes: Bool = true
    public var suppressRotatedZoom: Bool = true
    public var pointerSpeed: Double = 1.0
    public var scrollSpeed: Double = 1.0
    public var swapXYOverride: Bool = false
    public var invertXOverride: Bool = false
    public var invertYOverride: Bool = false

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case enabled, angle, scope, remapPointer, remapScroll, remapPageSwipes, remapDockSwipes
        case suppressRotatedZoom, pointerSpeed, scrollSpeed
        case swapXYOverride, invertXOverride, invertYOverride
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        angle = try c.decodeIfPresent(SpinAngle.self, forKey: .angle) ?? .deg0
        scope = try c.decodeIfPresent(TrackpadScope.self, forKey: .scope) ?? .builtInOnly
        remapPointer = try c.decodeIfPresent(Bool.self, forKey: .remapPointer) ?? true
        remapScroll = try c.decodeIfPresent(Bool.self, forKey: .remapScroll) ?? true
        remapPageSwipes = try c.decodeIfPresent(Bool.self, forKey: .remapPageSwipes) ?? true
        remapDockSwipes = try c.decodeIfPresent(Bool.self, forKey: .remapDockSwipes) ?? true
        suppressRotatedZoom = try c.decodeIfPresent(Bool.self, forKey: .suppressRotatedZoom) ?? true
        let rawPtrSpeed = try c.decodeIfPresent(Double.self, forKey: .pointerSpeed) ?? 1.0
        pointerSpeed = rawPtrSpeed.isFinite ? min(max(rawPtrSpeed, 0.1), 5.0) : 1.0
        let rawScrSpeed = try c.decodeIfPresent(Double.self, forKey: .scrollSpeed) ?? 1.0
        scrollSpeed = rawScrSpeed.isFinite ? min(max(rawScrSpeed, 0.1), 5.0) : 1.0
        swapXYOverride = try c.decodeIfPresent(Bool.self, forKey: .swapXYOverride) ?? false
        invertXOverride = try c.decodeIfPresent(Bool.self, forKey: .invertXOverride) ?? false
        invertYOverride = try c.decodeIfPresent(Bool.self, forKey: .invertYOverride) ?? false
    }

    /// True iff TrackpadEngine must actively intercept and transform events.
    public var isActive: Bool {
        enabled && (angle != .deg0 || swapXYOverride || invertXOverride || invertYOverride)
    }

    public var hasAxisOverrides: Bool {
        swapXYOverride || invertXOverride || invertYOverride
    }

    /// Single source of truth for resolving effective trackpad rotation angle across modes.
    public static func resolveEffectiveAngle(
        displayAngle: SpinAngle,
        isSelectedDisplayBuiltIn: Bool,
        mode: TrackpadMode,
        independentAngle: SpinAngle,
        scope: TrackpadScope,
        builtInDisplayAngle: SpinAngle? = nil
    ) -> SpinAngle {
        switch mode {
        case .off:
            return .deg0
        case .independent:
            return independentAngle
        case .linked:
            // Physical chassis invariant: built-in trackpad always follows the physical built-in screen
            // (never rotating when an external monitor rotates, and never resetting to 0° merely because
            // the user inspects an external monitor while the MacBook screen is rotated).
            if scope == .builtInOnly {
                if let builtInDisplayAngle {
                    return builtInDisplayAngle
                }
                return isSelectedDisplayBuiltIn ? displayAngle : .deg0
            }
            return displayAngle
        }
    }
}

/// Real-time normalized finger contact for the live calibration canvas.
public struct TouchPointSnapshot: Identifiable, Equatable, Sendable {
    public let id: Int32
    /// Normalized 0...1, Y-down for SwiftUI Canvas display.
    public let rawPoint: CGPoint
    /// Normalized 0...1, Y-down after applying SpinMac orientation transform.
    public let mappedPoint: CGPoint

    public init(id: Int32, rawPoint: CGPoint, mappedPoint: CGPoint) {
        self.id = id
        self.rawPoint = rawPoint
        self.mappedPoint = mappedPoint
    }
}

/// Typed core error surfaced to the presentation layer for localized messaging.
public enum SpinMacError: Equatable, Sendable {
    case displayRotationUnsupported
    case launchAtLoginFailed(String)
}
