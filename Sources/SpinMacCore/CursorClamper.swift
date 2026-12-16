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

/// Pure pointer integrator paired with SkyLight warp-suppression decoupling.
/// Cancels `_EVGSetMouseLocation`'s `[0x170]/[0x178]` warp-delta feedback loop (`L_n - L_{n-1}`) before rotation,
/// ignores lagging in-flight `event.location` during active strokes, and re-anchors cleanly after genuine idle gaps.
public struct PointerIntegrator: Sendable {
    public static let suppressionLeaseSeconds: Double = 8.0
    public static let leaseHardExpirySeconds: Double = 7.8
    private static let touchdownRefreshSeconds: Double = 5.5
    private static let pipeSettledIdleSeconds: Double = 0.35
    private static let knownWarpHistoryCapacity = 16

    public private(set) var isDecoupled = false
    public private(set) var virtualCursor: CGPoint = .zero
    public private(set) var lastWarpedPoint: CGPoint = .zero
    public private(set) var lastWarpTime: CFTimeInterval = 0
    public private(set) var lastMoveTime: CFTimeInterval = 0

    private var lastObservedHIDLocation: CGPoint?
    private var recentWarpedPoints: [CGPoint] = []

    public init() {}

    public struct StepOutcome: Equatable, Sendable {
        public let warpPoint: CGPoint
        public let rotatedSubpixelDX: Double
        public let rotatedSubpixelDY: Double
        public let integerDeltaX: Int64
        public let integerDeltaY: Int64
        public let shouldIssueWarp: Bool
    }

    public mutating func reset() {
        isDecoupled = false
        lastWarpTime = 0
        lastMoveTime = 0
        lastObservedHIDLocation = nil
        recentWarpedPoints.removeAll(keepingCapacity: true)
    }

    /// Keeps `lastObservedHIDLocation` synchronized when an external mouse drains `[0x170]/[0x178]`.
    public mutating func observeExternalPointerLocation(_ location: CGPoint) {
        lastObservedHIDLocation = location
    }

    private mutating func recordWarpedPoint(_ point: CGPoint) {
        if recentWarpedPoints.last == point { return }
        if recentWarpedPoints.count >= Self.knownWarpHistoryCapacity {
            recentWarpedPoints.removeFirst()
        }
        recentWarpedPoints.append(point)
    }

    private func isKnownWarpedPoint(_ point: CGPoint) -> Bool {
        recentWarpedPoints.contains {
            abs($0.x - point.x) <= 0.5 && abs($0.y - point.y) <= 0.5
        }
    }

    /// Pre-locks WindowServer cursor decoupling on initial finger touchdown (`cgType == 29`) without touching
    /// `lastObservedHIDLocation` (since `cgType == 29` does not drain WindowServer's `[0x170]/[0x178]` accumulators).
    public mutating func preAnchorOnTouchdown(
        eventLocation: CGPoint,
        displayBounds: [CGRect],
        now: CFTimeInterval
    ) -> CGPoint? {
        if isDecoupled && (now - lastWarpTime) < Self.touchdownRefreshSeconds {
            if (now - lastMoveTime) > Self.pipeSettledIdleSeconds,
               !isKnownWarpedPoint(eventLocation),
               hypot(eventLocation.x - lastWarpedPoint.x, eventLocation.y - lastWarpedPoint.y) > 2.5 {
                let clamped = CursorClamper.clamp(eventLocation, to: displayBounds)
                let rounded = CursorClamper.clamp(CGPoint(x: clamped.x.rounded(), y: clamped.y.rounded()), to: displayBounds)
                virtualCursor = clamped
                lastWarpedPoint = rounded
                lastWarpTime = now
                recordWarpedPoint(rounded)
                return rounded
            }
            return nil
        }

        let target: CGPoint
        if !isDecoupled || ((now - lastMoveTime) > Self.pipeSettledIdleSeconds
                            && !isKnownWarpedPoint(eventLocation)
                            && hypot(eventLocation.x - lastWarpedPoint.x, eventLocation.y - lastWarpedPoint.y) > 2.5) {
            target = CursorClamper.clamp(eventLocation, to: displayBounds)
            virtualCursor = target
        } else {
            target = lastWarpedPoint
        }
        let rounded = CursorClamper.clamp(CGPoint(x: target.x.rounded(), y: target.y.rounded()), to: displayBounds)
        isDecoupled = true
        lastWarpedPoint = rounded
        lastWarpTime = now
        recordWarpedPoint(rounded)
        return rounded
    }

    /// Computes the exact warp target to immediately re-establish `[0x1e0] = 1` after macOS resets decoupling
    /// on modifier keys (`specialKeyNotifyProc`) or app switches (`foregroundSwitchNotifyProc`).
    public mutating func rearmTargetAfterSystemReset(
        currentCursor: CGPoint?,
        displayBounds: [CGRect],
        now: CFTimeInterval
    ) -> CGPoint? {
        guard isDecoupled && (now - lastWarpTime) < Self.leaseHardExpirySeconds else { return nil }
        let activeStroke = (now - lastMoveTime) <= Self.pipeSettledIdleSeconds
        let target: CGPoint
        if activeStroke {
            target = lastWarpedPoint
        } else if let currentCursor {
            let clamped = CursorClamper.clamp(currentCursor, to: displayBounds)
            let rounded = CursorClamper.clamp(CGPoint(x: clamped.x.rounded(), y: clamped.y.rounded()), to: displayBounds)
            virtualCursor = clamped
            target = rounded
        } else {
            target = lastWarpedPoint
        }
        lastWarpedPoint = target
        lastWarpTime = now
        recordWarpedPoint(target)
        return target
    }

    public static func safeInt64(_ value: Double) -> Int64 {
        guard value.isFinite else { return 0 }
        let clamped = min(max(value.rounded(), Double(Int64.min / 2)), Double(Int64.max / 2))
        return Int64(clamped)
    }

    /// Extracts WindowServer's relative delta from `CGEvent.mouseEventDeltaX/Y`.
    public static func extractAcceleratedScreenDelta(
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
        transform: AxisTransform,
        pointerSpeed: Double,
        displayBounds: [CGRect],
        now: CFTimeInterval
    ) -> StepOutcome {
        guard rawScreenDX.isFinite, rawScreenDY.isFinite, pointerSpeed.isFinite else {
            let safeLoc = CursorClamper.clamp(eventLocation, to: displayBounds)
            return StepOutcome(
                warpPoint: safeLoc,
                rotatedSubpixelDX: 0,
                rotatedSubpixelDY: 0,
                integerDeltaX: 0,
                integerDeltaY: 0,
                shouldIssueWarp: false
            )
        }

        let leaseAlive = isDecoupled && (now - lastWarpTime) < Self.leaseHardExpirySeconds
        let pipeSettled = (now - lastMoveTime) > Self.pipeSettledIdleSeconds
        let knownWarpLoc = isDecoupled && isKnownWarpedPoint(eventLocation)

        // Cancel SkyLight `_EVGSetMouseLocation` warp delta injected into `[0x170]/[0x178]` on `WSHIDEventDispatchQueue`.
        let pureDX: Double
        let pureDY: Double
        var unexpectedCoupledMove = false
        var adoptedExternalWarpOrigin = false

        if knownWarpLoc {
            if let prevHID = lastObservedHIDLocation {
                pureDX = rawScreenDX - (eventLocation.x - prevHID.x)
                pureDY = rawScreenDY - (eventLocation.y - prevHID.y)
            } else {
                pureDX = rawScreenDX
                pureDY = rawScreenDY
            }
        } else if leaseAlive && !pipeSettled {
            // `[0x1e0]` dropped mid-stroke (e.g. modifier-key race): prior warp `prevHID -> lastWarpedPoint` was injected,
            // while coupled move `lastWarpedPoint -> eventLocation` canceled its own `_EVGSetMouseLocation` addition.
            unexpectedCoupledMove = true
            if let prevHID = lastObservedHIDLocation {
                pureDX = rawScreenDX - (lastWarpedPoint.x - prevHID.x)
                pureDY = rawScreenDY - (lastWarpedPoint.y - prevHID.y)
            } else {
                pureDX = rawScreenDX
                pureDY = rawScreenDY
            }
        } else if leaseAlive, let prevHID = lastObservedHIDLocation {
            let dLocX = eventLocation.x - prevHID.x
            let dLocY = eventLocation.y - prevHID.y
            let dLocNorm = hypot(dLocX, dLocY)
            let rawNorm = hypot(rawScreenDX, rawScreenDY)
            if dLocNorm > 2.5 && hypot(rawScreenDX - dLocX, rawScreenDY - dLocY) < max(rawNorm * 0.5, 2.0) {
                pureDX = rawScreenDX - dLocX
                pureDY = rawScreenDY - dLocY
                adoptedExternalWarpOrigin = true
            } else {
                pureDX = rawScreenDX
                pureDY = rawScreenDY
            }
        } else if isDecoupled, let prevHID = lastObservedHIDLocation {
            // Lease expired (> 7.8s): check if previous stroke's final warp `prevHID -> lastWarpedPoint` was still buffered in `[0x170]/[0x178]`.
            let trailX = lastWarpedPoint.x - prevHID.x
            let trailY = lastWarpedPoint.y - prevHID.y
            let candidateDX = rawScreenDX - trailX
            let candidateDY = rawScreenDY - trailY
            let expectedCoupled = CursorClamper.clamp(
                CGPoint(x: lastWarpedPoint.x + candidateDX, y: lastWarpedPoint.y + candidateDY),
                to: displayBounds
            )
            if hypot(eventLocation.x - expectedCoupled.x, eventLocation.y - expectedCoupled.y) <= 2.5 {
                pureDX = candidateDX
                pureDY = candidateDY
            } else {
                pureDX = rawScreenDX
                pureDY = rawScreenDY
            }
        } else {
            pureDX = rawScreenDX
            pureDY = rawScreenDY
        }

        lastObservedHIDLocation = eventLocation

        let externallyRelocated = pipeSettled && isDecoupled && !knownWarpLoc
            && hypot(eventLocation.x - lastWarpedPoint.x, eventLocation.y - lastWarpedPoint.y) > 2.5

        if pureDX == 0 && pureDY == 0 && leaseAlive && !unexpectedCoupledMove && !externallyRelocated {
            let refreshLease = (now - lastWarpTime) >= 1.0
            if refreshLease {
                lastWarpTime = now
                recordWarpedPoint(lastWarpedPoint)
            }
            return StepOutcome(
                warpPoint: lastWarpedPoint,
                rotatedSubpixelDX: 0,
                rotatedSubpixelDY: 0,
                integerDeltaX: 0,
                integerDeltaY: 0,
                shouldIssueWarp: refreshLease
            )
        }

        let rotated = transform.transformScreenDelta(dx: pureDX, dy: pureDY)
        let rotatedDX = rotated.dx * pointerSpeed
        let rotatedDY = rotated.dy * pointerSpeed

        let baseOrigin: CGPoint
        let previousPixel: CGPoint
        let forceWarp: Bool

        if leaseAlive && !externallyRelocated {
            baseOrigin = virtualCursor
            previousPixel = lastWarpedPoint
            forceWarp = unexpectedCoupledMove
        } else if adoptedExternalWarpOrigin {
            baseOrigin = CursorClamper.clamp(eventLocation, to: displayBounds)
            previousPixel = CGPoint(x: baseOrigin.x.rounded(), y: baseOrigin.y.rounded())
            forceWarp = true
        } else if isDecoupled && !externallyRelocated {
            let expectedUnrotated = CursorClamper.clamp(
                CGPoint(x: lastWarpedPoint.x + pureDX, y: lastWarpedPoint.y + pureDY),
                to: displayBounds
            )
            if hypot(eventLocation.x - expectedUnrotated.x, eventLocation.y - expectedUnrotated.y) <= 2.5 {
                baseOrigin = virtualCursor
                previousPixel = lastWarpedPoint
            } else {
                baseOrigin = Self.recoverPreMoveOrigin(eventLocation: eventLocation, rawDX: pureDX, rawDY: pureDY, bounds: displayBounds)
                previousPixel = CGPoint(x: baseOrigin.x.rounded(), y: baseOrigin.y.rounded())
            }
            forceWarp = true
        } else {
            baseOrigin = Self.recoverPreMoveOrigin(eventLocation: eventLocation, rawDX: pureDX, rawDY: pureDY, bounds: displayBounds)
            previousPixel = CGPoint(x: baseOrigin.x.rounded(), y: baseOrigin.y.rounded())
            forceWarp = true
        }

        let clamped = CursorClamper.clamp(CGPoint(x: baseOrigin.x + rotatedDX, y: baseOrigin.y + rotatedDY), to: displayBounds)
        let rounded = CursorClamper.clamp(CGPoint(x: clamped.x.rounded(), y: clamped.y.rounded()), to: displayBounds)

        let stepX = Self.safeInt64(rounded.x - previousPixel.x)
        let stepY = Self.safeInt64(rounded.y - previousPixel.y)
        let shouldWarp = forceWarp || rounded != lastWarpedPoint || (now - lastWarpTime) >= 1.0

        virtualCursor = clamped
        isDecoupled = true
        lastMoveTime = now
        if shouldWarp {
            lastWarpedPoint = rounded
            lastWarpTime = now
            recordWarpedPoint(rounded)
        }

        return StepOutcome(
            warpPoint: rounded,
            rotatedSubpixelDX: rotatedDX,
            rotatedSubpixelDY: rotatedDY,
            integerDeltaX: stepX,
            integerDeltaY: stepY,
            shouldIssueWarp: shouldWarp
        )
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
        if isDecoupled && (now - lastWarpTime) < Self.leaseHardExpirySeconds {
            if (now - lastMoveTime) <= Self.pipeSettledIdleSeconds
                || isKnownWarpedPoint(eventLocation)
                || hypot(eventLocation.x - lastWarpedPoint.x, eventLocation.y - lastWarpedPoint.y) <= 2.5 {
                return lastWarpedPoint
            }
        }
        return eventLocation
    }
}
