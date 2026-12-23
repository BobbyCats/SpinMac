import CoreGraphics
import Foundation
import Testing
@testable import SpinMacCore

@Suite("Multi-Display Topology, Linkage & Counter-Example Invariants")
struct DisplayTopologyTests {
    private let macBookBuiltIn = DisplayDescriptor(
        id: 1,
        persistentKey: DisplayDescriptor.builtInPersistentKey,
        rawName: "Built-in Liquid Retina XDR Display",
        isBuiltIn: true,
        isMain: false,
        canChangeOrientation: true,
        currentAngle: .deg0,
        bounds: CGRect(x: -1512, y: 180, width: 1512, height: 982)
    )

    private let externalMain = DisplayDescriptor(
        id: 42,
        persistentKey: "UUID-EXT-PRIMARY-4K",
        rawName: "LG UltraFine",
        isBuiltIn: false,
        isMain: true,
        canChangeOrientation: true,
        currentAngle: .deg0,
        bounds: CGRect(x: 0, y: 0, width: 2560, height: 1440)
    )

    private let externalSecondary = DisplayDescriptor(
        id: 55,
        persistentKey: "UUID-EXT-SIDE-2K",
        rawName: "Dell U2723QE",
        isBuiltIn: false,
        isMain: false,
        canChangeOrientation: true,
        currentAngle: .deg0,
        bounds: CGRect(x: 2560, y: 0, width: 2560, height: 1440)
    )

    @Test("Counter-example 1: External monitor as macOS Main Display still defaults to MacBook Built-in Display regardless of enumeration order")
    func externalPrimaryDefaultsToBuiltInDeterministically() {
        let orderA = DisplayTopology.sortDisplays([externalSecondary, externalMain, macBookBuiltIn])
        let orderB = DisplayTopology.sortDisplays([macBookBuiltIn, externalMain, externalSecondary])

        #expect(orderA.map(\.id) == [1, 42, 55])
        #expect(orderB.map(\.id) == [1, 42, 55])

        let resolvedA = DisplayTopology.resolveTargetDisplay(in: orderA, preferredKey: nil)
        let resolvedB = DisplayTopology.resolveTargetDisplay(in: orderB, preferredKey: nil)
        #expect(resolvedA?.id == 1)
        #expect(resolvedB?.id == 1)
        #expect(resolvedA?.isBuiltIn == true)

        // Mac mini / Mac Studio / MacBook Clamshell (no built-in display online): defaults to Main external display
        let desktopOrder = DisplayTopology.sortDisplays([externalSecondary, externalMain])
        #expect(desktopOrder.map(\.id) == [42, 55])
        #expect(DisplayTopology.resolveTargetDisplay(in: desktopOrder, preferredKey: nil)?.id == 42)
    }

    @Test("Counter-example 2: Hot-unplug, Thunderbolt port swap, and clamshell lid-close fallback never corrupt preferredDisplayKey")
    func hotPlugAndClamshellFallbackIdempotence() {
        // Explicit user preference for external side monitor
        let preferredKey: String? = "UUID-EXT-SIDE-2K"
        let allOnline = DisplayTopology.sortDisplays([macBookBuiltIn, externalMain, externalSecondary])
        #expect(DisplayTopology.resolveTargetDisplay(in: allOnline, preferredKey: preferredKey)?.id == 55)

        // Unplug external monitors (going mobile): non-destructively falls back to Built-in while keeping preferredKey
        let mobileOnly = [macBookBuiltIn]
        #expect(DisplayTopology.resolveTargetDisplay(in: mobileOnly, preferredKey: preferredKey)?.id == 1)

        // Reconnect external side monitor on a different port (new runtime CGDirectDisplayID 99, same hardware UUID)
        let reconnectedSide = DisplayDescriptor(
            id: 99,
            persistentKey: "UUID-EXT-SIDE-2K",
            rawName: "Dell U2723QE",
            isBuiltIn: false,
            isMain: false,
            canChangeOrientation: true,
            currentAngle: .deg90,
            bounds: CGRect(x: 2560, y: 0, width: 1440, height: 2560)
        )
        let deskReconnected = DisplayTopology.sortDisplays([macBookBuiltIn, externalMain, reconnectedSide])
        let rebound = DisplayTopology.resolveTargetDisplay(in: deskReconnected, preferredKey: preferredKey)
        #expect(rebound?.id == 99)
        #expect(rebound?.currentAngle == .deg90)

        // Default user (`preferredKey == nil`): close lid -> targets externalMain; reopen lid -> snaps back to builtIn
        let clamshell = [externalMain]
        #expect(DisplayTopology.resolveTargetDisplay(in: clamshell, preferredKey: nil)?.id == 42)
        let lidReopened = DisplayTopology.sortDisplays([externalMain, macBookBuiltIn])
        #expect(DisplayTopology.resolveTargetDisplay(in: lidReopened, preferredKey: nil)?.id == 1)
    }

    @Test("Counter-example 3: Inspecting or rotating an external monitor never breaks a rotated built-in MacBook trackpad or active status indicator")
    func crossDisplayTrackpadLinkageAndGlobalActivityTruth() {
        // Rotate built-in MacBook display optimistically to 270° while externalMain stays at 0°
        let afterBuiltInSpin = DisplayTopology.applyingOptimisticAngle(
            .deg270,
            for: 1,
            in: [macBookBuiltIn, externalMain]
        )
        let selectedExternal = afterBuiltInSpin.first(where: { $0.id == 42 })!
        #expect(selectedExternal.currentAngle == .deg0)

        // User switches UI target selector to inspect External Display (0°):
        // Physical MacBook screen is STILL at 270°, so built-in trackpad MUST stay at 270° (never snap back to 0°!)
        let padWhileInspectingExternal = DisplayTopology.resolveEffectiveTrackpadAngle(
            displays: afterBuiltInSpin,
            selectedDisplay: selectedExternal,
            mode: .linked,
            independentAngle: .deg0,
            scope: .builtInOnly
        )
        #expect(padWhileInspectingExternal == .deg270)
        #expect(
            DisplayTopology.isAnyRotationActive(
                displays: afterBuiltInSpin,
                trackpadMode: .linked,
                effectiveTrackpadAngle: padWhileInspectingExternal,
                hasAxisOverrides: false
            ) == true
        )

        // Reverse: Built-in MacBook is flat (0°), External Display is rotated to 90°
        let afterExternalSpin = DisplayTopology.applyingOptimisticAngle(
            .deg90,
            for: 42,
            in: [macBookBuiltIn, externalMain]
        )
        let rotatedExternal = afterExternalSpin.first(where: { $0.id == 42 })!
        let flatBuiltIn = afterExternalSpin.first(where: { $0.id == 1 })!

        // Built-in trackpad stays 0°, whereas an external Magic Trackpad (`.externalOnly`) follows the 90° external display
        #expect(
            DisplayTopology.resolveEffectiveTrackpadAngle(
                displays: afterExternalSpin,
                selectedDisplay: rotatedExternal,
                mode: .linked,
                independentAngle: .deg270,
                scope: .builtInOnly
            ) == .deg0
        )
        #expect(
            DisplayTopology.resolveEffectiveTrackpadAngle(
                displays: afterExternalSpin,
                selectedDisplay: rotatedExternal,
                mode: .linked,
                independentAngle: .deg270,
                scope: .externalOnly
            ) == .deg90
        )

        // Switching UI selector back to flat Built-in (0°) STILL reports global rotation active because External is at 90°
        #expect(
            DisplayTopology.isAnyRotationActive(
                displays: afterExternalSpin,
                trackpadMode: .linked,
                effectiveTrackpadAngle: .deg0,
                hasAxisOverrides: false
            ) == true
        )
        #expect(flatBuiltIn.currentAngle == .deg0)
    }

    @Test("Counter-example 4a: 10-second safety rollback transaction stays bound to its physical display across UI target switches and unplugs")
    func pendingRevertDisplayBindingIsolation() {
        let rotatedBuiltIn = DisplayTopology.applyingOptimisticAngle(.deg270, for: 1, in: [macBookBuiltIn])[0]
        let rotatedExternal = DisplayTopology.applyingOptimisticAngle(.deg90, for: 42, in: [externalMain])[0]

        let pendingExternalRevert = PendingRevertState(
            displayID: 42,
            persistentKey: "UUID-EXT-PRIMARY-4K",
            previousAngle: .deg0,
            newAngle: .deg90
        )

        // User switches UI focus to rotatedBuiltIn (id: 1) before the 10s countdown finishes:
        // Rollback target MUST still resolve to external monitor 42, never built-in 1!
        #expect(pendingExternalRevert.resolvedOnlineDisplayID(in: [rotatedBuiltIn, rotatedExternal]) == 42)

        // Reconfiguration assigns external monitor a new runtime ID 88 (same hardware UUID): still resolves accurately
        let renumberedExternal = DisplayDescriptor(
            id: 88,
            persistentKey: "UUID-EXT-PRIMARY-4K",
            rawName: "LG UltraFine",
            isBuiltIn: false,
            isMain: true,
            canChangeOrientation: true,
            currentAngle: .deg90,
            bounds: CGRect(x: 0, y: 0, width: 1440, height: 2560)
        )
        #expect(pendingExternalRevert.resolvedOnlineDisplayID(in: [rotatedBuiltIn, renumberedExternal]) == 88)

        // External monitor unplugged mid-countdown: resolves to nil instead of reverting Built-in!
        #expect(pendingExternalRevert.resolvedOnlineDisplayID(in: [rotatedBuiltIn]) == nil)
    }

    @Test("Counter-example 4b: Negative-origin rotated built-in display adjacent to primary external display clamps and crosses seam cleanly")
    func negativeOriginMultiDisplaySeamAndDeadCorner() {
        let leftPortraitBuiltIn = CGRect(x: -982, y: 0, width: 982, height: 1512)
        let rightExternalMain = CGRect(x: 0, y: 0, width: 2560, height: 1440)
        let topologyBounds = [leftPortraitBuiltIn, rightExternalMain]

        let transform = AxisTransform(angle: .deg270)
        var integrator = PointerIntegrator()

        // Start inside negative-X built-in display at (-10, 600); swipe physical down (+25 Y) -> visual RIGHT (+25 X) across x = 0 seam!
        _ = integrator.preAnchorOnTouchdown(eventLocation: CGPoint(x: -10, y: 600), displayBounds: topologyBounds, now: 1.0)
        let crossSeam = integrator.step(
            eventLocation: CGPoint(x: -10, y: 600),
            rawScreenDX: 0,
            rawScreenDY: 25,
            transform: transform,
            pointerSpeed: 1.0,
            displayBounds: topologyBounds,
            now: 1.008
        )
        #expect(crossSeam.warpPoint == CGPoint(x: 15, y: 600))

        // Dead-corner overhang at (-0.3, 1480) (below externalMain's 1440 bottom edge) clamps to (-1, 1480) on built-in display
        let deadCorner = CursorClamper.clamp(CGPoint(x: 0, y: 1480), to: topologyBounds)
        #expect(deadCorner == CGPoint(x: -1, y: 1480))
    }
}
