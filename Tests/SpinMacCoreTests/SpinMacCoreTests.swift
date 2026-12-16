import CoreGraphics
import Foundation
import Testing
@testable import SpinMacCore

@Suite("SpinMac Core Orientation & Decoupling Invariants")
struct SpinMacCoreTests {
    @Test("0° is strict identity")
    func zeroDegreeIdentity() {
        let t = AxisTransform(angle: .deg0)
        let out = t.transformScreenDelta(dx: 12, dy: -7)
        #expect(out.dx == 12)
        #expect(out.dy == -7)
    }

    @Test("90° (CGDisplayRotation 90° CW: physical left edge is visual top) maps deltas cleanly")
    func deg90ScreenDelta() {
        let t = AxisTransform(angle: .deg90)
        // Physical left (-x) -> visual up (-y)
        let up = t.transformScreenDelta(dx: -10, dy: 0)
        #expect(up.dx == 0)
        #expect(up.dy == -10)

        // Physical up (-y, toward hinge) -> visual right (+x)
        let right = t.transformScreenDelta(dx: 0, dy: -10)
        #expect(right.dx == 10)
        #expect(right.dy == 0)
    }

    @Test("270° (CGDisplayRotation 270° CW: physical right edge is visual top) is exact opposite of 90°")
    func deg270ScreenDelta() {
        let t = AxisTransform(angle: .deg270)
        // Physical right (+x) -> visual up (-y)
        let up = t.transformScreenDelta(dx: 10, dy: 0)
        #expect(up.dx == 0)
        #expect(up.dy == -10)

        // Physical down (+y, toward user) -> visual right (+x)
        let right = t.transformScreenDelta(dx: 0, dy: 10)
        #expect(right.dx == 10)
        #expect(right.dy == 0)
    }

    @Test("180° inverts both axes")
    func deg180ScreenDelta() {
        let t = AxisTransform(angle: .deg180)
        let out = t.transformScreenDelta(dx: 8, dy: -5)
        #expect(out.dx == -8)
        #expect(out.dy == 5)
    }

    @Test("Dock swipe axes rotate consistently at 90° (Spaces <-> Mission Control)")
    func dockSwipe90() {
        let t = AxisTransform(angle: .deg90)
        // Physical left swipe (motion 1, progress -0.6) -> visual UP Mission Control (motion 2, progress +0.6)
        let mc = t.transformDockSwipe(motion: 1, progress: -0.6)
        #expect(mc.motion == 2)
        #expect(abs(mc.progress - 0.6) < 0.0001)

        // Physical up swipe (motion 2, progress +0.5) -> visual RIGHT Spaces (motion 1, progress +0.5)
        let sp = t.transformDockSwipe(motion: 2, progress: 0.5)
        #expect(sp.motion == 1)
        #expect(abs(sp.progress - 0.5) < 0.0001)
    }

    @Test("Normalized touch point rotation preserves center and maps edges accurately")
    func normalizedPoint90() {
        let t = AxisTransform(angle: .deg90)
        let center = t.transformNormalizedYDownPoint(CGPoint(x: 0.5, y: 0.5))
        #expect(abs(center.x - 0.5) < 0.0001)
        #expect(abs(center.y - 0.5) < 0.0001)

        // At 90° CW, physical left edge (x=0, y=0.5) maps to visual top (x=0.5, y=0.0)
        let leftMid = t.transformNormalizedYDownPoint(CGPoint(x: 0.0, y: 0.5))
        #expect(abs(leftMid.x - 0.5) < 0.0001)
        #expect(abs(leftMid.y - 0.0) < 0.0001)
    }

    @Test("Auto-calibrate infers exact angle for upward swipe in all 4 orientations")
    func autoCalibrateInference() {
        // 0°: physical swipe UP -> dy < 0
        #expect(AxisTransform.inferAngleForUpwardSwipe(rawYDownDeltaX: 0.02, rawYDownDeltaY: -0.35) == .deg0)
        // 90° CW: physical left edge is top -> swipe left (dx < 0)
        #expect(AxisTransform.inferAngleForUpwardSwipe(rawYDownDeltaX: -0.38, rawYDownDeltaY: -0.04) == .deg90)
        // 180°: inverted -> swipe down (dy > 0)
        #expect(AxisTransform.inferAngleForUpwardSwipe(rawYDownDeltaX: -0.02, rawYDownDeltaY: 0.35) == .deg180)
        // 270° CW: physical right edge is top -> swipe right (dx > 0)
        #expect(AxisTransform.inferAngleForUpwardSwipe(rawYDownDeltaX: 0.40, rawYDownDeltaY: 0.03) == .deg270)
        // Tiny accidental tap rejected
        #expect(AxisTransform.inferAngleForUpwardSwipe(rawYDownDeltaX: 0.03, rawYDownDeltaY: -0.04) == nil)
    }

    @Test("TrackpadConfig isActive stays false at 0° without overrides and when disabled")
    func trackpadConfigActivityInvariant() {
        var cfg = TrackpadConfig()
        #expect(cfg.isActive == false)

        cfg.angle = .deg270
        #expect(cfg.isActive == true)

        cfg.enabled = false
        #expect(cfg.isActive == false)

        cfg.enabled = true
        cfg.angle = .deg0
        cfg.invertXOverride = true
        #expect(cfg.isActive == true)
    }

    @Test("Decoupled TrackpadMode resolves linked, independent, external-isolation, and off correctly")
    func decoupledTrackpadResolution() {
        // Linked on built-in display follows display angle
        #expect(
            TrackpadConfig.resolveEffectiveAngle(
                displayAngle: .deg270,
                isSelectedDisplayBuiltIn: true,
                mode: .linked,
                independentAngle: .deg90,
                scope: .builtInOnly
            ) == .deg270
        )

        // Linked on external display does NOT accidentally rotate built-in trackpad
        #expect(
            TrackpadConfig.resolveEffectiveAngle(
                displayAngle: .deg270,
                isSelectedDisplayBuiltIn: false,
                mode: .linked,
                independentAngle: .deg90,
                scope: .builtInOnly
            ) == .deg0
        )

        // Linked on external display DOES rotate if scope targets external Magic Trackpad
        #expect(
            TrackpadConfig.resolveEffectiveAngle(
                displayAngle: .deg270,
                isSelectedDisplayBuiltIn: false,
                mode: .linked,
                independentAngle: .deg90,
                scope: .externalOnly
            ) == .deg270
        )

        // Independent mode completely decouples trackpad from display (0° screen + 270° trackpad)
        #expect(
            TrackpadConfig.resolveEffectiveAngle(
                displayAngle: .deg0,
                isSelectedDisplayBuiltIn: true,
                mode: .independent,
                independentAngle: .deg270,
                scope: .builtInOnly
            ) == .deg270
        )

        // Independent mode allows mismatched angles (90° display + 180° trackpad)
        #expect(
            TrackpadConfig.resolveEffectiveAngle(
                displayAngle: .deg90,
                isSelectedDisplayBuiltIn: true,
                mode: .independent,
                independentAngle: .deg180,
                scope: .allTrackpads
            ) == .deg180
        )

        // Off mode always resolves to 0°
        #expect(
            TrackpadConfig.resolveEffectiveAngle(
                displayAngle: .deg270,
                isSelectedDisplayBuiltIn: true,
                mode: .off,
                independentAngle: .deg180,
                scope: .allTrackpads
            ) == .deg0
        )
    }

    @Test("CursorClamper keeps points inside multi-display union and snaps cleanly to nearest display edge")
    func multiDisplayCursorClamping() {
        let left = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let right = CGRect(x: 1440, y: 0, width: 1920, height: 1080)
        let displays = [left, right]

        // Inside left display -> untouched
        let inside = CursorClamper.clamp(CGPoint(x: 400, y: 300), to: displays)
        #expect(inside == CGPoint(x: 400, y: 300))

        // Far negative X -> clamped to left minX
        let clampedLeft = CursorClamper.clamp(CGPoint(x: -50, y: 200), to: displays)
        #expect(clampedLeft == CGPoint(x: 0, y: 200))

        // Far right X -> clamped to right maxX - 1
        let clampedRight = CursorClamper.clamp(CGPoint(x: 4000, y: 500), to: displays)
        #expect(clampedRight == CGPoint(x: 3359, y: 500))
    }

    @Test("TrackpadScope matches built-in vs external devices accurately")
    func trackpadScopeMatching() {
        #expect(TrackpadScope.builtInOnly.matches(isBuiltIn: true) == true)
        #expect(TrackpadScope.builtInOnly.matches(isBuiltIn: false) == false)
        #expect(TrackpadScope.externalOnly.matches(isBuiltIn: true) == false)
        #expect(TrackpadScope.externalOnly.matches(isBuiltIn: false) == true)
        #expect(TrackpadScope.allTrackpads.matches(isBuiltIn: true) == true)
        #expect(TrackpadScope.allTrackpads.matches(isBuiltIn: false) == true)
    }

    @Test("Flat-chassis contentTopDegrees matches AxisTransform visual-UP direction across all 4 angles")
    func contentTopDegreesInvariant() {
        // 0° -> up (0°), 90° -> left (-90°), 180° -> down (180°), 270° -> right (+90°)
        #expect(SpinAngle.deg0.contentTopDegrees == 0)
        #expect(SpinAngle.deg90.contentTopDegrees == -90)
        #expect(SpinAngle.deg180.contentTopDegrees == 180)
        #expect(SpinAngle.deg270.contentTopDegrees == 90)

        for angle in SpinAngle.allCases {
            // Arrow pointing in contentTopDegrees (clockwise from up 0,-1) equals physical vector that maps to visual UP (0,-1).
            let rad = angle.contentTopDegrees * .pi / 180.0
            let physDx = sin(rad)
            let physDy = -cos(rad)
            let mapped = AxisTransform(angle: angle).transformScreenDelta(dx: physDx, dy: physDy)
            #expect(abs(mapped.dx) < 0.0001)
            #expect(abs(mapped.dy - (-1.0)) < 0.0001)
        }
    }

    @Test("PointerIntegrator cancels unrotated WindowServer VBL recoil, warp-delta feedback, and accumulates sub-pixel motion")
    func pointerIntegratorRecoilAndSubpixel() {
        let bounds = [CGRect(x: 0, y: 0, width: 1440, height: 900)]
        let deg270 = AxisTransform(angle: .deg270)
        var integrator = PointerIntegrator()

        // Frame 1 (coupled touchdown from (500, 500)): WindowServer moved cursor unrotated +12 in X -> (512, 500).
        // At 270°, physical (+12, 0) maps to visual UP (0, -12). Must land at (500, 488), zero X drift!
        let f1 = integrator.step(
            eventLocation: CGPoint(x: 512, y: 500),
            rawScreenDX: 12, rawScreenDY: 0,
            transform: deg270, pointerSpeed: 1.0,
            displayBounds: bounds, now: 100.0
        )
        #expect(f1.warpPoint == CGPoint(x: 500, y: 488))
        #expect(f1.integerDeltaX == 0)
        #expect(f1.integerDeltaY == -12)
        #expect(f1.shouldIssueWarp == true)

        // Frame 1 warped (512, 500) -> (500, 488), so SkyLight `_EVGSetMouseLocation` injects (-12, -12) into `[0x170]/[0x178]`.
        // Sub-pixel micro-aiming (+0.35pt physical Y -> +0.35pt visual X at 270°) arrives on top of (-12, -12):
        let s1 = integrator.step(
            eventLocation: CGPoint(x: 500, y: 488),
            rawScreenDX: -12, rawScreenDY: -12 + 0.35,
            transform: deg270, pointerSpeed: 1.0,
            displayBounds: bounds, now: 100.01
        )
        #expect(s1.warpPoint == CGPoint(x: 500, y: 488))
        #expect(s1.shouldIssueWarp == false)

        // Next frame at (500, 488) has zero warp injection (0, 0) + another +0.35pt physical Y -> crosses 0.5 rounding to X = 501!
        let s2 = integrator.step(
            eventLocation: CGPoint(x: 500, y: 488),
            rawScreenDX: 0, rawScreenDY: 0.35,
            transform: deg270, pointerSpeed: 1.0,
            displayBounds: bounds, now: 100.02
        )
        #expect(s2.warpPoint == CGPoint(x: 501, y: 488))
        #expect(s2.integerDeltaX == 1)
        #expect(s2.shouldIssueWarp == true)

        // External mouse moves cursor while idle (> 0.35s) to (1100, 720);
        // next rotated trackpad stroke (+6, 0) -> (1106, 720) re-anchors at (1100, 714).
        integrator.reset()
        integrator.observeExternalPointerLocation(CGPoint(x: 1100, y: 720))
        let handoff = integrator.step(
            eventLocation: CGPoint(x: 1106, y: 720),
            rawScreenDX: 6, rawScreenDY: 0,
            transform: deg270, pointerSpeed: 1.0,
            displayBounds: bounds, now: 101.0
        )
        #expect(handoff.warpPoint == CGPoint(x: 1100, y: 714))

        // Screen-edge slide after lease expiry (x == 0, rawScreenDX = -15 clamped by WindowServer to 0) at 90° CW:
        // physical (-15, 0) -> visual UP (0, -15); must NOT bounce +15px inward off the left edge!
        let deg90 = AxisTransform(angle: .deg90)
        integrator.reset()
        _ = integrator.preAnchorOnTouchdown(eventLocation: CGPoint(x: 0, y: 400), displayBounds: bounds, now: 102.0)
        let edgeSlide = integrator.step(
            eventLocation: CGPoint(x: 0, y: 400),
            rawScreenDX: -15, rawScreenDY: 0,
            transform: deg90, pointerSpeed: 1.0,
            displayBounds: bounds, now: 112.0
        )
        #expect(edgeSlide.warpPoint == CGPoint(x: 0, y: 385))
    }

    @Test("Legacy v0.2.6 TrackpadConfig JSON decodes losslessly with suppressRotatedZoom defaulting to true")
    func legacyTrackpadConfigBackwardCompatibility() throws {
        let legacyJSON = """
        {"remapDockSwipes":true,"invertYOverride":false,"remapPointer":true,"angle":270,"remapScroll":true,"remapPageSwipes":true,"pointerSpeed":1.25,"swapXYOverride":false,"scope":"builtInOnly","invertXOverride":true,"enabled":true,"scrollSpeed":0.85}
        """.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(TrackpadConfig.self, from: legacyJSON)
        #expect(decoded.angle == .deg270)
        #expect(decoded.pointerSpeed == 1.25)
        #expect(decoded.scrollSpeed == 0.85)
        #expect(decoded.invertXOverride == true)
        #expect(decoded.suppressRotatedZoom == true)
        #expect(HIDInputDeviceKind.builtInTrackpad.matches(scope: .builtInOnly) == true)
        #expect(HIDInputDeviceKind.externalTrackpad.matches(scope: .builtInOnly) == false)
        #expect(HIDInputDeviceKind.externalMouse.matches(scope: .allTrackpads) == false)
        #expect(HIDInputDeviceKind.otherHID.matches(scope: .allTrackpads) == false)
    }

    @Test("Pipelined fast-swipe frames with lagging pre-warp event.location and delayed _EVGSetMouseLocation warp feedback never jitter or rubber-band")
    func fastSwipePipelinedEventsNeverRubberBand() {
        let bounds = [CGRect(x: 0, y: 0, width: 1329, height: 2056)]
        let transform = AxisTransform(angle: .deg270)
        var integrator = PointerIntegrator()

        let pre = integrator.preAnchorOnTouchdown(eventLocation: CGPoint(x: 500, y: 1000), displayBounds: bounds, now: 10.0)
        #expect(pre == CGPoint(x: 500, y: 1000))

        // Simulate realistic WindowServer 120Hz pipeline where warps land on `WSHIDEventDispatchQueue` 2 frames later,
        // injecting `(L_n - L_{n-1})` into `[0x170]/[0x178]` whenever they land!
        var evgLocationQueue: [CGPoint] = [CGPoint(x: 500, y: 1000), CGPoint(x: 500, y: 1000)]
        var prevEVG = CGPoint(x: 500, y: 1000)
        var t = 10.008

        for _ in 0..<10 {
            let currentEVG = evgLocationQueue.removeFirst()
            let injectedWarpX = currentEVG.x - prevEVG.x
            let injectedWarpY = currentEVG.y - prevEVG.y
            prevEVG = currentEVG

            // User moves purely rightward (+35, 0) on physical trackpad -> visual UP (0, -35) at 270°
            let out = integrator.step(
                eventLocation: currentEVG,
                rawScreenDX: 35.0 + injectedWarpX,
                rawScreenDY: 0.0 + injectedWarpY,
                transform: transform,
                pointerSpeed: 1.0,
                displayBounds: bounds,
                now: t
            )
            evgLocationQueue.append(out.warpPoint)

            // Companion `cgType == 29` frame arriving 0.1ms later with stale `currentEVG` MUST pin to `out.warpPoint`!
            let companionPre = integrator.preAnchorOnTouchdown(
                eventLocation: currentEVG,
                displayBounds: bounds,
                now: t + 0.0002
            )
            let pinned = integrator.currentPinnedLocation(fallback: currentEVG, now: t + 0.0002)
            #expect(companionPre == nil)
            #expect(pinned == out.warpPoint)
            #expect(out.integerDeltaX == 0)
            #expect(out.integerDeltaY == -35)
            t += 0.008
        }

        // 10 fast frames * -35px = -350px straight UP: (500, 1000) -> (500, 650), ZERO X drift & ZERO oscillation!
        #expect(integrator.lastWarpedPoint == CGPoint(x: 500, y: 650))
    }

    @Test("Live hardware 270° trace replay eliminates _EVGSetMouseLocation 90° spiral jitter and Shake-to-Locate reversals")
    func liveHardwareWarpFeedbackCancellationAndMonotonicLocations() {
        let bounds = [CGRect(x: 0, y: 0, width: 1329, height: 2056)]
        let transform = AxisTransform(angle: .deg270)
        var integrator = PointerIntegrator()

        // Touchdown `cgType == 29` at (110, 102)
        _ = integrator.preAnchorOnTouchdown(eventLocation: CGPoint(x: 110, y: 102), displayBounds: bounds, now: 1.0)
        var wsCursor = CGPoint(x: 110, y: 102)
        var prevWSCursor = wsCursor
        var emittedLocations: [CGPoint] = []
        var t = 1.008

        // Replay pure rightward finger strokes `[(0,0), (1,0), (1,0), (1,0), (1,0), (1,0)]` through real `_EVGSetMouseLocation` math:
        let pureFingerDeltas: [(Double, Double)] = [(0, 0), (1, 0), (1, 0), (1, 0), (1, 0), (1, 0)]
        for (fdx, fdy) in pureFingerDeltas {
            let warpFeedbackX = wsCursor.x - prevWSCursor.x
            let warpFeedbackY = wsCursor.y - prevWSCursor.y
            prevWSCursor = wsCursor

            let out = integrator.step(
                eventLocation: wsCursor,
                rawScreenDX: fdx + warpFeedbackX,
                rawScreenDY: fdy + warpFeedbackY,
                transform: transform,
                pointerSpeed: 1.0,
                displayBounds: bounds,
                now: t
            )
            emittedLocations.append(out.warpPoint)

            // Companion Digitizer (`29`) & Pressure (`34`) events arrive before warp updates `wsCursor`:
            emittedLocations.append(integrator.currentPinnedLocation(fallback: wsCursor, now: t + 0.0001))
            emittedLocations.append(integrator.currentPinnedLocation(fallback: wsCursor, now: t + 0.0002))

            if out.shouldIssueWarp {
                wsCursor = out.warpPoint
            }
            t += 0.008
        }

        // Must move strictly vertically UP from (110, 102) -> (110, 97) with 0 sideways X drift (never 109, 108, 107!)
        #expect(integrator.lastWarpedPoint == CGPoint(x: 110, y: 97))

        // Verify ZERO velocity sign reversals across all interleaved cgType 5 / 29 / 34 events (`_PKGFindCursorEventObserver` safe!)
        for i in 1..<emittedLocations.count {
            #expect(emittedLocations[i].x == 110)
            #expect(emittedLocations[i].y <= emittedLocations[i - 1].y)
        }
    }

    @Test("Mid-stroke modifier-key decoupling drop cancels prior warp feedback and forces immediate re-decoupling")
    func midStrokeModifierKeyDecouplingDropRecovery() {
        let bounds = [CGRect(x: 0, y: 0, width: 1329, height: 2056)]
        let transform = AxisTransform(angle: .deg270)
        var integrator = PointerIntegrator()

        _ = integrator.preAnchorOnTouchdown(eventLocation: CGPoint(x: 500, y: 800), displayBounds: bounds, now: 5.0)

        // Frame 1: pure (+10, 0) -> warps (500, 800) -> (500, 790) (injects (0, -10) into `[0x178]`).
        let f1 = integrator.step(
            eventLocation: CGPoint(x: 500, y: 800),
            rawScreenDX: 10, rawScreenDY: 0,
            transform: transform, pointerSpeed: 1.0,
            displayBounds: bounds, now: 5.008
        )
        #expect(f1.warpPoint == CGPoint(x: 500, y: 790))

        // Modifier key (`⌘`) drops `[0x1e0] = 0` mid-stroke! Next frame (+8, 0) moves coupled cursor from (500, 790) -> (508, 790)
        // while `[0x170]/[0x178]` carries (+8, -10). Must cancel (0, -10), move straight UP to (500, 782), and force warp!
        let f2 = integrator.step(
            eventLocation: CGPoint(x: 508, y: 790),
            rawScreenDX: 8, rawScreenDY: -10,
            transform: transform, pointerSpeed: 1.0,
            displayBounds: bounds, now: 5.016
        )
        #expect(f2.warpPoint == CGPoint(x: 500, y: 782))
        #expect(f2.shouldIssueWarp == true)
    }
}
