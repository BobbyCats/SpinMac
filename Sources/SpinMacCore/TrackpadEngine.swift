import AppKit
import CoreGraphics
import Foundation

/// Clean-room dual-tap macOS trackpad rotation engine on a dedicated `.userInteractive` CFRunLoop thread.
public final class TrackpadEngine: @unchecked Sendable {
    private final class TapCallbackBox: @unchecked Sendable {
        private let lock = NSLock()
        weak var owner: TrackpadEngine?
        init(_ owner: TrackpadEngine) { self.owner = owner }
        func currentOwner() -> TrackpadEngine? {
            lock.lock()
            defer { lock.unlock() }
            return owner
        }
        func detach() {
            lock.lock()
            owner = nil
            lock.unlock()
        }
    }

    private let lock = NSLock()
    private var config = TrackpadConfig()

    private var workerThread: Thread?
    private var workerRunLoop: CFRunLoop?
    private var hidTap: CFMachPort?
    private var hidRunLoopSource: CFRunLoopSource?
    private var sessionTap: CFMachPort?
    private var sessionRunLoopSource: CFRunLoopSource?
    private var tapBoxPtr: UnsafeMutableRawPointer?
    private var isStartingTapThread = false
    private var appSwitchObserver: NSObjectProtocol?
    private var screenObserver: NSObjectProtocol?

    private var integrator = PointerIntegrator()
    private var displayBoundsCache: [CGRect] = DisplayEngine.activeDisplayBoundsList()
    private var lastKnownRealDevice: HIDInputDeviceKind = .noSender
    private var lastScrollMatchedScope = false

    public let multitouchMonitor: MultitouchMonitor
    public private(set) var isTapInstalled = false

    public init(multitouchMonitor: MultitouchMonitor = MultitouchMonitor()) {
        self.multitouchMonitor = multitouchMonitor
        atexit {
            if let loc = CGEvent(source: nil)?.location {
                HIDEventRewriter.shared.releaseDecoupledWarp(at: loc)
            }
        }
        appSwitchObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.rearmDecouplingAfterSystemReset()
        }
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.refreshDisplayBounds()
        }
    }

    deinit {
        if let appSwitchObserver { NSWorkspace.shared.notificationCenter.removeObserver(appSwitchObserver) }
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        stop()
    }

    public func updateConfig(_ newConfig: TrackpadConfig) {
        lock.lock()
        let wasActive = config.isActive
        config = newConfig
        let shouldBeActive = newConfig.isActive
        let installed = isTapInstalled
        let hTap = hidTap
        let sTap = sessionTap
        lock.unlock()

        if shouldBeActive {
            refreshDisplayBounds()
            DispatchQueue.global(qos: .userInitiated).async {
                HIDEventRewriter.shared.refreshDeviceRegistry()
            }
            if !installed {
                _ = startEventTapThread()
            } else {
                if let hTap { CGEvent.tapEnable(tap: hTap, enable: true) }
                if let sTap { CGEvent.tapEnable(tap: sTap, enable: true) }
            }
        } else {
            if let hTap { CGEvent.tapEnable(tap: hTap, enable: false) }
            if let sTap { CGEvent.tapEnable(tap: sTap, enable: false) }
            if wasActive {
                releaseHardwareDecoupling(at: nil)
            }
        }
    }

    public func refreshDevices() {
        HIDEventRewriter.shared.refreshDeviceRegistry()
        multitouchMonitor.refreshDevicesIfRunning()
    }

    public func refreshDisplayBounds() {
        let bounds = DisplayEngine.activeDisplayBoundsList()
        lock.lock()
        displayBoundsCache = bounds
        lock.unlock()
    }

    public func stop() {
        lock.lock()
        let hTap = hidTap
        let hSrc = hidRunLoopSource
        let sTap = sessionTap
        let sSrc = sessionRunLoopSource
        let rl = workerRunLoop
        let boxPtr = tapBoxPtr
        hidTap = nil
        hidRunLoopSource = nil
        sessionTap = nil
        sessionRunLoopSource = nil
        workerRunLoop = nil
        workerThread = nil
        tapBoxPtr = nil
        isTapInstalled = false
        isStartingTapThread = false
        lock.unlock()

        if let boxPtr {
            Unmanaged<TapCallbackBox>.fromOpaque(boxPtr).takeUnretainedValue().detach()
        }
        if let hTap {
            CGEvent.tapEnable(tap: hTap, enable: false)
            CFMachPortInvalidate(hTap)
        }
        if let sTap {
            CGEvent.tapEnable(tap: sTap, enable: false)
            CFMachPortInvalidate(sTap)
        }
        releaseHardwareDecoupling(at: nil)

        if let rl {
            CFRunLoopPerformBlock(rl, CFRunLoopMode.commonModes.rawValue) {
                if let hSrc { CFRunLoopRemoveSource(rl, hSrc, .commonModes) }
                if let sSrc { CFRunLoopRemoveSource(rl, sSrc, .commonModes) }
                if let boxPtr { Unmanaged<TapCallbackBox>.fromOpaque(boxPtr).release() }
                CFRunLoopStop(rl)
            }
            CFRunLoopWakeUp(rl)
        } else if let boxPtr {
            Unmanaged<TapCallbackBox>.fromOpaque(boxPtr).release()
        }
    }

    @discardableResult
    private func startEventTapThread() -> Bool {
        lock.lock()
        if isTapInstalled || isStartingTapThread {
            let already = isTapInstalled
            lock.unlock()
            return already
        }
        isStartingTapThread = true
        let boxPtr = Unmanaged.passRetained(TapCallbackBox(self)).toOpaque()
        let boxAddr = Int(bitPattern: boxPtr)
        tapBoxPtr = boxPtr
        lock.unlock()

        let ready = DispatchSemaphore(value: 0)
        let thread = Thread { [weak self] in
            guard let ptr = UnsafeMutableRawPointer(bitPattern: boxAddr) else {
                ready.signal()
                return
            }
            let currentRL = CFRunLoopGetCurrent()!
            let ok = self?.installTaps(on: currentRL, boxPtr: ptr) ?? false
            if !ok {
                self?.clearFailedTapStart(boxPtr: ptr)
            }
            ready.signal()
            if ok { CFRunLoopRun() }
        }
        thread.name = "SpinMac.EventTapThread"
        thread.qualityOfService = .userInteractive

        lock.lock()
        workerThread = thread
        lock.unlock()

        thread.start()
        _ = ready.wait(timeout: .now() + .seconds(2))

        lock.lock()
        isStartingTapThread = false
        let installed = isTapInstalled
        lock.unlock()
        return installed
    }

    private func clearFailedTapStart(boxPtr: UnsafeMutableRawPointer) {
        var shouldRelease = false
        lock.lock()
        if tapBoxPtr == boxPtr {
            tapBoxPtr = nil
            workerThread = nil
            shouldRelease = true
        }
        lock.unlock()
        if shouldRelease {
            let box = Unmanaged<TapCallbackBox>.fromOpaque(boxPtr).takeRetainedValue()
            box.detach()
        }
    }

    private func installTaps(on runLoop: CFRunLoop, boxPtr: UnsafeMutableRawPointer) -> Bool {
        let hidTypes: [CGEventType] = [
            .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged,
            .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp,
            .flagsChanged,
            HIDEventRewriter.rawGestureEventType,
        ]
        let hidMask = hidTypes.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1.rawValue) }

        guard let createdHIDTap = CGEvent.tapCreate(
            tap: .cghidEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: hidMask,
            callback: Self.hidCallback,
            userInfo: boxPtr
        ) else {
            return false
        }

        let sessionMask: CGEventMask =
            (1 << CGEventType.scrollWheel.rawValue)
            | (1 << HIDEventRewriter.rawGestureEventType.rawValue)
        let createdSessionTap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: sessionMask,
            callback: Self.sessionCallback,
            userInfo: boxPtr
        )

        let hidSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, createdHIDTap, 0)
        CFRunLoopAddSource(runLoop, hidSource, .commonModes)

        var sessionSource: CFRunLoopSource?
        if let createdSessionTap {
            sessionSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, createdSessionTap, 0)
            CFRunLoopAddSource(runLoop, sessionSource, .commonModes)
        }

        lock.lock()
        guard tapBoxPtr == boxPtr else {
            lock.unlock()
            CFMachPortInvalidate(createdHIDTap)
            if let createdSessionTap { CFMachPortInvalidate(createdSessionTap) }
            return false
        }
        let activeNow = config.isActive
        workerRunLoop = runLoop
        hidTap = createdHIDTap
        hidRunLoopSource = hidSource
        sessionTap = createdSessionTap
        sessionRunLoopSource = sessionSource
        isTapInstalled = true
        lock.unlock()

        CGEvent.tapEnable(tap: createdHIDTap, enable: activeNow)
        if let createdSessionTap { CGEvent.tapEnable(tap: createdSessionTap, enable: activeNow) }
        return true
    }

    private func releaseHardwareDecoupling(at explicitLocation: CGPoint?) {
        lock.lock()
        let wasDecoupled = integrator.isDecoupled
        let fallbackLoc = integrator.lastWarpedPoint
        integrator.reset()
        lock.unlock()

        guard wasDecoupled else { return }
        let loc = explicitLocation ?? CGEvent(source: nil)?.location ?? fallbackLoc
        HIDEventRewriter.shared.releaseDecoupledWarp(at: loc)
    }

    private func rearmDecouplingAfterSystemReset() {
        let now = CFAbsoluteTimeGetCurrent()
        lock.lock()
        let shouldCheck = config.isActive && config.remapPointer && integrator.isDecoupled && (now - integrator.lastWarpTime) < 3.0
        let pin = integrator.lastWarpedPoint
        lock.unlock()

        guard shouldCheck,
              let current = CGEvent(source: nil)?.location,
              hypot(current.x - pin.x, current.y - pin.y) <= 1.5 else { return }
        HIDEventRewriter.shared.performDecoupledWarp(to: pin, leaseSeconds: PointerIntegrator.suppressionLeaseSeconds)
    }

    private func recordRealDeviceIfKnown(_ kind: HIDInputDeviceKind) {
        guard kind == .builtInTrackpad || kind == .externalTrackpad || kind == .nonTrackpad else { return }
        lock.lock()
        lastKnownRealDevice = kind
        lock.unlock()
    }

    private func matchesTargetTrackpad(deviceKind: HIDInputDeviceKind, scope: TrackpadScope, allowSessionContinuation: Bool) -> Bool {
        switch deviceKind {
        case .builtInTrackpad, .externalTrackpad:
            return deviceKind.matches(scope: scope)
        case .nonTrackpad, .unknownSender:
            // Unknown hot-plugged SenderID is NEVER rotated (prevents rotating newly plugged external mice).
            return false
        case .noSender:
            guard allowSessionContinuation else { return false }
            lock.lock()
            let last = lastKnownRealDevice
            lock.unlock()
            return last.matches(scope: scope)
        }
    }

    private static let hidCallback: CGEventTapCallBack = { _, type, event, userInfo in
        guard let userInfo,
              let owner = Unmanaged<TapCallbackBox>.fromOpaque(userInfo).takeUnretainedValue().currentOwner() else {
            return Unmanaged.passUnretained(event)
        }
        return owner.handleHIDEvent(type: type, event: event)
    }

    private static let sessionCallback: CGEventTapCallBack = { _, type, event, userInfo in
        guard let userInfo,
              let owner = Unmanaged<TapCallbackBox>.fromOpaque(userInfo).takeUnretainedValue().currentOwner() else {
            return Unmanaged.passUnretained(event)
        }
        return owner.handleSessionEvent(type: type, event: event)
    }

    private func handleHIDEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            lock.lock()
            let tap = hidTap
            let active = config.isActive
            lock.unlock()
            releaseHardwareDecoupling(at: nil)
            if active, let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)
        }

        if type == .flagsChanged {
            rearmDecouplingAfterSystemReset()
            return Unmanaged.passUnretained(event)
        }

        lock.lock()
        let cfg = config
        let bounds = displayBoundsCache
        lock.unlock()

        guard cfg.isActive else {
            releaseHardwareDecoupling(at: event.location)
            return Unmanaged.passUnretained(event)
        }

        let now = CFAbsoluteTimeGetCurrent()
        let deviceKind = HIDEventRewriter.shared.classifyDevice(for: event)
        recordRealDeviceIfKnown(deviceKind)

        let allowNoSenderGesture = (type == HIDEventRewriter.rawGestureEventType)
        guard matchesTargetTrackpad(deviceKind: deviceKind, scope: cfg.scope, allowSessionContinuation: allowNoSenderGesture) else {
            if deviceKind == .nonTrackpad || deviceKind == .unknownSender {
                releaseHardwareDecoupling(at: event.location)
            }
            return Unmanaged.passUnretained(event)
        }

        let transform = AxisTransform(config: cfg)

        if type == HIDEventRewriter.rawGestureEventType {
            if cfg.suppressRotatedZoom && cfg.angle != .deg0 && HIDEventRewriter.shared.isZoomGestureEvent(event) {
                return nil
            }
            if cfg.remapDockSwipes,
               event.getIntegerValueField(HIDEventRewriter.cgFieldGestureHIDType) == HIDEventRewriter.gestureSubtypeDockSwipe {
                HIDEventRewriter.shared.rewriteGestureEvent(event, transform: transform, remapDockSwipes: true, remapPageSwipes: false)
            }
            return Unmanaged.passUnretained(event)
        }

        switch type {
        case .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp:
            lock.lock()
            let pinned = integrator.currentPinnedLocation(fallback: event.location, now: now)
            lock.unlock()
            event.location = pinned
            return Unmanaged.passUnretained(event)

        case .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
            guard cfg.remapPointer else {
                releaseHardwareDecoupling(at: event.location)
                return Unmanaged.passUnretained(event)
            }

            let raw = PointerIntegrator.extractRawScreenDelta(
                intDX: event.getIntegerValueField(.mouseEventDeltaX),
                intDY: event.getIntegerValueField(.mouseEventDeltaY),
                subpixelDX: event.getDoubleValueField(HIDEventRewriter.cgFieldMouseSubpixelDeltaX),
                subpixelDY: event.getDoubleValueField(HIDEventRewriter.cgFieldMouseSubpixelDeltaY)
            )
            if raw.dx == 0 && raw.dy == 0 {
                return Unmanaged.passUnretained(event)
            }

            let rotated = transform.transformScreenDelta(dx: raw.dx, dy: raw.dy)
            let dx = rotated.dx * cfg.pointerSpeed
            let dy = rotated.dy * cfg.pointerSpeed

            lock.lock()
            guard config.isActive && config.remapPointer else {
                lock.unlock()
                releaseHardwareDecoupling(at: event.location)
                return Unmanaged.passUnretained(event)
            }
            let outcome = integrator.step(
                eventLocation: event.location,
                rawScreenDX: raw.dx,
                rawScreenDY: raw.dy,
                rotatedDX: dx,
                rotatedDY: dy,
                displayBounds: bounds,
                now: now
            )
            lock.unlock()

            if outcome.shouldIssueWarp {
                HIDEventRewriter.shared.performDecoupledWarp(
                    to: outcome.warpPoint,
                    leaseSeconds: PointerIntegrator.suppressionLeaseSeconds
                )
            }

            event.location = outcome.warpPoint
            event.setIntegerValueField(.mouseEventDeltaX, value: outcome.integerDeltaX)
            event.setIntegerValueField(.mouseEventDeltaY, value: outcome.integerDeltaY)
            event.setDoubleValueField(HIDEventRewriter.cgFieldMouseSubpixelDeltaX, value: dx)
            event.setDoubleValueField(HIDEventRewriter.cgFieldMouseSubpixelDeltaY, value: dy)
            HIDEventRewriter.shared.rewritePointerHIDEvent(on: event, transform: transform, speed: cfg.pointerSpeed)
            return Unmanaged.passUnretained(event)

        default:
            return Unmanaged.passUnretained(event)
        }
    }

    private func handleSessionEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            lock.lock()
            let tap = sessionTap
            let active = config.isActive
            lock.unlock()
            if active, let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)
        }

        lock.lock()
        let cfg = config
        lock.unlock()
        guard cfg.isActive else { return Unmanaged.passUnretained(event) }

        let deviceKind = HIDEventRewriter.shared.classifyDevice(for: event)
        recordRealDeviceIfKnown(deviceKind)
        let transform = AxisTransform(config: cfg)

        if type == .scrollWheel {
            guard event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0 else {
                return Unmanaged.passUnretained(event)
            }
            let momentumPhase = event.getIntegerValueField(.scrollWheelEventMomentumPhase)
            let directMatch = matchesTargetTrackpad(deviceKind: deviceKind, scope: cfg.scope, allowSessionContinuation: true)

            lock.lock()
            if momentumPhase == 0 { lastScrollMatchedScope = directMatch }
            let shouldRemap = directMatch || (momentumPhase != 0 && lastScrollMatchedScope && deviceKind != .nonTrackpad)
            lock.unlock()

            guard shouldRemap && cfg.remapScroll else { return Unmanaged.passUnretained(event) }
            let speed = cfg.scrollSpeed

            let rD = transform.transformScreenDelta(
                dx: event.getDoubleValueField(.scrollWheelEventDeltaAxis2),
                dy: event.getDoubleValueField(.scrollWheelEventDeltaAxis1)
            )
            let rPt = transform.transformScreenDelta(
                dx: event.getDoubleValueField(.scrollWheelEventPointDeltaAxis2),
                dy: event.getDoubleValueField(.scrollWheelEventPointDeltaAxis1)
            )
            let rFp = transform.transformScreenDelta(
                dx: event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2),
                dy: event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1)
            )

            event.setIntegerValueField(.scrollWheelEventDeltaAxis2, value: PointerIntegrator.safeInt64(rD.dx * speed))
            event.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: PointerIntegrator.safeInt64(rD.dy * speed))
            event.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: PointerIntegrator.safeInt64(rPt.dx * speed))
            event.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: PointerIntegrator.safeInt64(rPt.dy * speed))
            if rFp.dx.isFinite && rFp.dy.isFinite {
                event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: rFp.dx * speed)
                event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: rFp.dy * speed)
            }

            if cfg.remapPageSwipes {
                HIDEventRewriter.shared.rewriteScrollHIDEvent(on: event, transform: transform, speed: speed)
            }
            return Unmanaged.passUnretained(event)
        }

        if type == HIDEventRewriter.rawGestureEventType {
            guard matchesTargetTrackpad(deviceKind: deviceKind, scope: cfg.scope, allowSessionContinuation: true) else {
                return Unmanaged.passUnretained(event)
            }
            if cfg.suppressRotatedZoom && cfg.angle != .deg0 && HIDEventRewriter.shared.isZoomGestureEvent(event) {
                return nil
            }
            let hidType = event.getIntegerValueField(HIDEventRewriter.cgFieldGestureHIDType)
            if hidType != HIDEventRewriter.gestureSubtypeDockSwipe && cfg.remapPageSwipes {
                HIDEventRewriter.shared.rewriteGestureEvent(event, transform: transform, remapDockSwipes: false, remapPageSwipes: true)
            }
            return Unmanaged.passUnretained(event)
        }

        return Unmanaged.passUnretained(event)
    }
}
