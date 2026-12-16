import CoreGraphics
import Foundation

/// Pure multi-display cursor coordinate clamping logic.
public enum CursorClamper {
    /// Clamps `point` into the union of active display rectangles, snapping to the nearest edge if outside.
    public static func clamp(_ point: CGPoint, to boundsList: [CGRect]) -> CGPoint {
        guard !boundsList.isEmpty else { return point }
        if boundsList.contains(where: { $0.contains(point) }) {
            return point
        }
        guard let nearest = boundsList.min(by: {
            distanceSquared(point, to: $0) < distanceSquared(point, to: $1)
        }) else {
            return point
        }
        let maxX = max(nearest.minX, nearest.maxX - 1)
        let maxY = max(nearest.minY, nearest.maxY - 1)
        return CGPoint(
            x: min(max(point.x, nearest.minX), maxX),
            y: min(max(point.y, nearest.minY), maxY)
        )
    }

    private static func distanceSquared(_ p: CGPoint, to rect: CGRect) -> Double {
        let cx = min(max(p.x, rect.minX), rect.maxX)
        let cy = min(max(p.y, rect.minY), rect.maxY)
        let dx = p.x - cx
        let dy = p.y - cy
        return dx * dx + dy * dy
    }
}

/// Pure sub-pixel pointer integrator with WindowServer recoil cancellation and screen-edge clamping safety.
public struct PointerIntegrator: Sendable {
    public static let suppressionLeaseSeconds: Double = 8.0
    private static let leaseSafeMarginSeconds: Double = 7.2

    public private(set) var isDecoupled = false
    public private(set) var virtualCursor: CGPoint = .zero
    public private(set) var lastWarpedPoint: CGPoint = .zero
    public private(set) var lastWarpTime: CFTimeInterval = 0

    public init() {}

    public struct StepOutcome: Equatable, Sendable {
        public let warpPoint: CGPoint
        public let integerDeltaX: Int64
        public let integerDeltaY: Int64
        public let shouldIssueWarp: Bool
    }

    public mutating func reset() {
        isDecoupled = false
        lastWarpTime = 0
    }

    public static func safeInt64(_ value: Double) -> Int64 {
        guard value.isFinite else { return 0 }
        let clamped = min(max(value.rounded(), Double(Int64.min / 2)), Double(Int64.max / 2))
        return Int64(clamped)
    }

    public static func extractRawScreenDelta(
        intDX: Int64,
        intDY: Int64,
        subpixelDX: Double,
        subpixelDY: Double
    ) -> (dx: Double, dy: Double) {
        let iDX = Double(intDX)
        let iDY = Double(intDY)
        if subpixelDX.isFinite && subpixelDY.isFinite,
           (subpixelDX != 0 || subpixelDY != 0),
           abs(subpixelDX - iDX) <= 1.5,
           abs(subpixelDY - iDY) <= 1.5 {
            return (subpixelDX, subpixelDY)
        }
        return (iDX, iDY)
    }

    public mutating func step(
        eventLocation: CGPoint,
        rawScreenDX: Double,
        rawScreenDY: Double,
        rotatedDX: Double,
        rotatedDY: Double,
        displayBounds: [CGRect],
        now: CFTimeInterval
    ) -> StepOutcome {
        guard rotatedDX.isFinite, rotatedDY.isFinite, rawScreenDX.isFinite, rawScreenDY.isFinite else {
            let safeLoc = CursorClamper.clamp(eventLocation, to: displayBounds)
            return StepOutcome(warpPoint: safeLoc, integerDeltaX: 0, integerDeltaY: 0, shouldIssueWarp: false)
        }

        let leaseValid = isDecoupled && (now - lastWarpTime) < Self.leaseSafeMarginSeconds
        let locationMatchesWarp = hypot(eventLocation.x - lastWarpedPoint.x, eventLocation.y - lastWarpedPoint.y) <= 1.5
        let needsReanchor = !leaseValid || !locationMatchesWarp

        let baseOrigin: CGPoint
        let previousPixel: CGPoint
        if !needsReanchor {
            baseOrigin = virtualCursor
            previousPixel = lastWarpedPoint
        } else if isDecoupled {
            // Check if WindowServer simply moved unrotated from `lastWarpedPoint` (clamped at display edges).
            // Preserves exact edge origin without bouncing inward when sliding along a screen boundary.
            let expectedUnrotated = CursorClamper.clamp(
                CGPoint(x: lastWarpedPoint.x + rawScreenDX, y: lastWarpedPoint.y + rawScreenDY),
                to: displayBounds
            )
            if hypot(eventLocation.x - expectedUnrotated.x, eventLocation.y - expectedUnrotated.y) <= 2.5 {
                baseOrigin = virtualCursor
                previousPixel = lastWarpedPoint
            } else {
                baseOrigin = Self.recoverPreMoveOrigin(eventLocation: eventLocation, rawDX: rawScreenDX, rawDY: rawScreenDY, bounds: displayBounds)
                previousPixel = CGPoint(x: baseOrigin.x.rounded(), y: baseOrigin.y.rounded())
            }
        } else {
            baseOrigin = Self.recoverPreMoveOrigin(eventLocation: eventLocation, rawDX: rawScreenDX, rawDY: rawScreenDY, bounds: displayBounds)
            previousPixel = CGPoint(x: baseOrigin.x.rounded(), y: baseOrigin.y.rounded())
        }

        let clamped = CursorClamper.clamp(CGPoint(x: baseOrigin.x + rotatedDX, y: baseOrigin.y + rotatedDY), to: displayBounds)
        let rounded = CursorClamper.clamp(CGPoint(x: clamped.x.rounded(), y: clamped.y.rounded()), to: displayBounds)

        let stepX = Self.safeInt64(rounded.x - previousPixel.x)
        let stepY = Self.safeInt64(rounded.y - previousPixel.y)
        let shouldWarp = needsReanchor || rounded != lastWarpedPoint || (now - lastWarpTime) >= 1.0

        virtualCursor = clamped
        isDecoupled = true
        if shouldWarp {
            lastWarpedPoint = rounded
            lastWarpTime = now
        }

        return StepOutcome(warpPoint: rounded, integerDeltaX: stepX, integerDeltaY: stepY, shouldIssueWarp: shouldWarp)
    }

    private static func recoverPreMoveOrigin(
        eventLocation: CGPoint,
        rawDX: Double,
        rawDY: Double,
        bounds: [CGRect]
    ) -> CGPoint {
        var ox = eventLocation.x - rawDX
        var oy = eventLocation.y - rawDY
        if let box = bounds.first(where: { $0.insetBy(dx: -2, dy: -2).contains(eventLocation) }) {
            if (eventLocation.x <= box.minX + 1 && rawDX < 0) || (eventLocation.x >= box.maxX - 2 && rawDX > 0) {
                ox = eventLocation.x
            }
            if (eventLocation.y <= box.minY + 1 && rawDY < 0) || (eventLocation.y >= box.maxY - 2 && rawDY > 0) {
                oy = eventLocation.y
            }
        }
        return CursorClamper.clamp(CGPoint(x: ox, y: oy), to: bounds)
    }

    public func currentPinnedLocation(fallback eventLocation: CGPoint, now: CFTimeInterval) -> CGPoint {
        if isDecoupled,
           (now - lastWarpTime) < Self.leaseSafeMarginSeconds,
           hypot(eventLocation.x - lastWarpedPoint.x, eventLocation.y - lastWarpedPoint.y) <= 2.0 {
            return lastWarpedPoint
        }
        return eventLocation
    }
}
