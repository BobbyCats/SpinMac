import CoreGraphics
import Foundation

/// Pure multi-display topology, target resolution, and physical trackpad linkage invariants.
/// Separates:
/// 1. Physical hardware topology (`[DisplayDescriptor]`)
/// 2. Persisted user target policy (`preferredKey: String?`) vs non-destructive runtime fallback
/// 3. Physical chassis linkage (built-in trackpad binds to physical built-in display, not UI inspector focus)
/// 4. Global active rotation indicator across all connected displays
public enum DisplayTopology {
    /// Deterministic display ordering:
    /// 1. MacBook built-in display first
    /// 2. Primary (`isMain`) external display second
    /// 3. Left-to-right spatial order (`bounds.minX`, `bounds.minY`), tie-broken by `id`
    public static func sortDisplays(_ displays: [DisplayDescriptor]) -> [DisplayDescriptor] {
        displays.sorted { lhs, rhs in
            if lhs.isBuiltIn != rhs.isBuiltIn { return lhs.isBuiltIn }
            if lhs.isMain != rhs.isMain { return lhs.isMain }
            if lhs.bounds.minX != rhs.bounds.minX { return lhs.bounds.minX < rhs.bounds.minX }
            if lhs.bounds.minY != rhs.bounds.minY { return lhs.bounds.minY < rhs.bounds.minY }
            return lhs.id < rhs.id
        }
    }

    /// Resolves which display SpinMac should control without mutating `preferredKey` during offline fallbacks:
    /// 1. Exact match on user's persisted `preferredKey` if currently online
    /// 2. Built-in MacBook display (even when an external monitor is configured as macOS Main Display)
    /// 3. Main display (Mac mini / Mac Studio / MacBook Clamshell mode)
    /// 4. First rotatable display, else first online display
    public static func resolveTargetDisplay(
        in displays: [DisplayDescriptor],
        preferredKey: String?
    ) -> DisplayDescriptor? {
        guard !displays.isEmpty else { return nil }
        if let preferredKey,
           let explicit = displays.first(where: { $0.persistentKey == preferredKey }) {
            return explicit
        }
        if let builtIn = displays.first(where: \.isBuiltIn) {
            return builtIn
        }
        if let main = displays.first(where: \.isMain) {
            return main
        }
        if let rotatable = displays.first(where: \.canChangeOrientation) {
            return rotatable
        }
        return displays.first
    }

    /// Applies an immediate in-memory orientation update on successful `setOrientation` so derived trackpad
    /// linkage and status-bar indicators never observe a stale 320ms pre-reconfiguration angle.
    public static func applyingOptimisticAngle(
        _ angle: SpinAngle,
        for displayID: CGDirectDisplayID,
        in displays: [DisplayDescriptor]
    ) -> [DisplayDescriptor] {
        displays.map { descriptor in
            guard descriptor.id == displayID else { return descriptor }
            var updated = descriptor
            updated.currentAngle = angle
            return updated
        }
    }

    /// Resolves effective physical trackpad angle across multi-display topologies.
    /// In `.linked` mode with `.builtInOnly` scope, the built-in trackpad always follows the physical
    /// built-in MacBook screen's live orientation — inspecting or rotating an external monitor never
    /// breaks an already-rotated MacBook trackpad, nor accidentally rotates a flat MacBook trackpad.
    public static func resolveEffectiveTrackpadAngle(
        displays: [DisplayDescriptor],
        selectedDisplay: DisplayDescriptor?,
        fallbackDisplayAngle: SpinAngle = .deg0,
        mode: TrackpadMode,
        independentAngle: SpinAngle,
        scope: TrackpadScope
    ) -> SpinAngle {
        let activeDisplayAngle = selectedDisplay?.currentAngle ?? fallbackDisplayAngle
        let isSelectedBuiltIn = selectedDisplay?.isBuiltIn ?? false
        let liveBuiltInAngle = displays.first(where: \.isBuiltIn)?.currentAngle
        return TrackpadConfig.resolveEffectiveAngle(
            displayAngle: activeDisplayAngle,
            isSelectedDisplayBuiltIn: isSelectedBuiltIn,
            mode: mode,
            independentAngle: independentAngle,
            scope: scope,
            builtInDisplayAngle: liveBuiltInAngle
        )
    }

    /// True when ANY connected display is rotated away from 0° or trackpad remapping is actively engaged.
    public static func isAnyRotationActive(
        displays: [DisplayDescriptor],
        fallbackDisplayAngle: SpinAngle = .deg0,
        trackpadMode: TrackpadMode,
        effectiveTrackpadAngle: SpinAngle,
        hasAxisOverrides: Bool
    ) -> Bool {
        let anyDisplayRotated = displays.isEmpty
            ? (fallbackDisplayAngle != .deg0)
            : displays.contains(where: { $0.currentAngle != .deg0 })
        let trackpadRotated = trackpadMode != .off && (effectiveTrackpadAngle != .deg0 || hasAxisOverrides)
        return anyDisplayRotated || trackpadRotated
    }
}
