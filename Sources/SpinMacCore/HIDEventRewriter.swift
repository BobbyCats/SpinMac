import CoreGraphics
import Foundation

/// Synchronous classification of an event's physical input source via in-band IOHIDEvent SenderID.
public enum HIDInputDeviceKind: Equatable, Sendable {
    case builtInTrackpad
    case externalTrackpad
    case nonTrackpad
    case noSender
    case unknownSender

    public func matches(scope: TrackpadScope) -> Bool {
        switch self {
        case .builtInTrackpad: return scope.matches(isBuiltIn: true)
        case .externalTrackpad: return scope.matches(isBuiltIn: false)
        case .nonTrackpad, .noSender, .unknownSender: return false
        }
    }
}

/// Dynamically binds SkyLight + IOKit HID accessors for synchronous device identification,
/// serialized WindowServer warp-suppression decoupling, sub-pixel pointer rewriting, and gesture rotation.
public final class HIDEventRewriter: @unchecked Sendable {
    public static let shared = HIDEventRewriter()

    public static let rawGestureEventType = CGEventType(rawValue: 29)!
    public static let cgFieldGestureHIDType = CGEventField(rawValue: 110)!
    public static let cgFieldMouseSubpixelDeltaX = CGEventField(rawValue: 167)!
    public static let cgFieldMouseSubpixelDeltaY = CGEventField(rawValue: 168)!
    public static let gestureSubtypeZoom: Int64 = 8
    public static let gestureSubtypeZoomToggle: Int64 = 22
    public static let gestureSubtypeNavSwipe: Int64 = 29
    public static let gestureSubtypeDockSwipe: Int64 = 30
    public static let gestureSubtypeSmartMagnify: Int64 = 32

    private typealias CopyHIDEventFn = @convention(c) (CGEvent) -> UnsafeMutableRawPointer?
    private typealias SetHIDEventFn = @convention(c) (CGEvent, UnsafeMutableRawPointer) -> Void
    private typealias SetSuppressionFn = @convention(c) (Double) -> Int32
    private typealias GetTypeFn = @convention(c) (UnsafeMutableRawPointer) -> UInt32
    private typealias GetSenderIDFn = @convention(c) (UnsafeMutableRawPointer) -> UInt64
    private typealias GetFloatFn = @convention(c) (UnsafeMutableRawPointer, UInt32) -> Double
    private typealias SetFloatFn = @convention(c) (UnsafeMutableRawPointer, UInt32, Double) -> Void
    private typealias GetIntFn = @convention(c) (UnsafeMutableRawPointer, UInt32) -> Int64
    private typealias SetIntFn = @convention(c) (UnsafeMutableRawPointer, UInt32, Int64) -> Void
    private typealias GetChildrenFn = @convention(c) (UnsafeMutableRawPointer) -> Unmanaged<CFArray>?
    private typealias CreateClientFn = @convention(c) (CFAllocator?) -> UnsafeMutableRawPointer?
    private typealias CopyServicesFn = @convention(c) (UnsafeMutableRawPointer) -> Unmanaged<CFArray>?
    private typealias CopyPropertyFn = @convention(c) (UnsafeMutableRawPointer, CFString) -> Unmanaged<CFTypeRef>?
    private typealias GetRegistryIDFn = @convention(c) (UnsafeMutableRawPointer) -> Unmanaged<CFTypeRef>?

    private static let kIOHIDEventTypeScroll: UInt32 = 6
    private static let kIOHIDEventTypeZoom: UInt32 = 8
    private static let kIOHIDEventTypeNavigationSwipe: UInt32 = 16
    private static let kIOHIDEventTypePointer: UInt32 = 17
    private static let kIOHIDEventTypeZoomToggle: UInt32 = 22
    private static let kIOHIDEventTypeDockSwipe: UInt32 = 23

    private static let kIOHIDEventFieldScrollX: UInt32 = (6 << 16) | 0
    private static let kIOHIDEventFieldScrollY: UInt32 = (6 << 16) | 1
    private static let kIOHIDEventFieldNavSwipePositionX: UInt32 = (16 << 16) | 0
    private static let kIOHIDEventFieldNavSwipePositionY: UInt32 = (16 << 16) | 1
    private static let kIOHIDEventFieldNavSwipeMotion: UInt32 = (16 << 16) | 4
    private static let kIOHIDEventFieldNavSwipeProgress: UInt32 = (16 << 16) | 5
    private static let kIOHIDEventFieldPointerX: UInt32 = (17 << 16) | 0
    private static let kIOHIDEventFieldPointerY: UInt32 = (17 << 16) | 1
    private static let kIOHIDEventFieldDockSwipeMotion: UInt32 = (23 << 16) | 0
    private static let kIOHIDEventFieldDockSwipeProgress: UInt32 = (23 << 16) | 1
    private static let kIOHIDEventFieldDockSwipePositionX: UInt32 = (23 << 16) | 2
    private static let kIOHIDEventFieldDockSwipePositionY: UInt32 = (23 << 16) | 3

    private static let cgFieldGestureSwipeMotion = CGEventField(rawValue: 123)!
    private static let cgFieldGestureSwipeProgress = CGEventField(rawValue: 124)!
    private static let cgFieldGestureSwipePositionX = CGEventField(rawValue: 125)!
    private static let cgFieldGestureSwipePositionY = CGEventField(rawValue: 126)!

    private let copyHIDEvent: CopyHIDEventFn?
    private let setHIDEvent: SetHIDEventFn?
    private let setSuppression: SetSuppressionFn?
    private let getType: GetTypeFn?
    private let getSenderID: GetSenderIDFn?
    private let getFloat: GetFloatFn?
    private let setFloat: SetFloatFn?
    private let getInt: GetIntFn?
    private let setInt: SetIntFn?
    private let getChildren: GetChildrenFn?
    private let createClient: CreateClientFn?
    private let copyServices: CopyServicesFn?
    private let copyProperty: CopyPropertyFn?
    private let getRegistryID: GetRegistryIDFn?

    private let cacheLock = NSLock()
    private let warpLock = NSLock()
    private var senderCache: [UInt64: HIDInputDeviceKind] = [:]
    private var isAsyncScanInFlight = false
    private var lastAsyncScanTime: CFTimeInterval = 0

    private init() {
        let sl = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
        let io = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY)

        copyHIDEvent = sl.flatMap { dlsym($0, "SLEventCopyIOHIDEvent") ?? dlsym($0, "CGEventCopyIOHIDEvent") }
            .map { unsafeBitCast($0, to: CopyHIDEventFn.self) }
        setHIDEvent = sl.flatMap { dlsym($0, "SLEventSetIOHIDEvent") }
            .map { unsafeBitCast($0, to: SetHIDEventFn.self) }
        setSuppression = sl.flatMap { dlsym($0, "SLSSetLocalEventsSuppressionInterval") }
            .map { unsafeBitCast($0, to: SetSuppressionFn.self) }
        getType = io.flatMap { dlsym($0, "IOHIDEventGetType") }.map { unsafeBitCast($0, to: GetTypeFn.self) }
        getSenderID = io.flatMap { dlsym($0, "IOHIDEventGetSenderID") }.map { unsafeBitCast($0, to: GetSenderIDFn.self) }
        getFloat = io.flatMap { dlsym($0, "IOHIDEventGetFloatValue") }.map { unsafeBitCast($0, to: GetFloatFn.self) }
        setFloat = io.flatMap { dlsym($0, "IOHIDEventSetFloatValue") }.map { unsafeBitCast($0, to: SetFloatFn.self) }
        getInt = io.flatMap { dlsym($0, "IOHIDEventGetIntegerValue") }.map { unsafeBitCast($0, to: GetIntFn.self) }
        setInt = io.flatMap { dlsym($0, "IOHIDEventSetIntegerValue") }.map { unsafeBitCast($0, to: SetIntFn.self) }
        getChildren = io.flatMap { dlsym($0, "IOHIDEventGetChildren") }.map { unsafeBitCast($0, to: GetChildrenFn.self) }
        createClient = io.flatMap { dlsym($0, "IOHIDEventSystemClientCreate") }.map { unsafeBitCast($0, to: CreateClientFn.self) }
        copyServices = io.flatMap { dlsym($0, "IOHIDEventSystemClientCopyServices") }.map { unsafeBitCast($0, to: CopyServicesFn.self) }
        copyProperty = io.flatMap { dlsym($0, "IOHIDServiceClientCopyProperty") }.map { unsafeBitCast($0, to: CopyPropertyFn.self) }
        getRegistryID = io.flatMap { dlsym($0, "IOHIDServiceClientGetRegistryID") }.map { unsafeBitCast($0, to: GetRegistryIDFn.self) }

        refreshDeviceRegistry()
    }

    public var isAvailable: Bool {
        copyHIDEvent != nil && getType != nil && getFloat != nil && setFloat != nil
    }

    /// Atomically sets SkyLight's warp-suppression lease and warps cursor without racing concurrent callers.
    public func performDecoupledWarp(to point: CGPoint, leaseSeconds: Double) {
        warpLock.lock()
        defer { warpLock.unlock() }
        applySuppressionLocked(leaseSeconds)
        CGWarpMouseCursorPosition(point)
    }

    /// Atomically ends WindowServer's `CGXDecoupleCursorAndMouse` lease (`0.0s` warp) and restores default `0.25s`.
    public func releaseDecoupledWarp(at point: CGPoint) {
        warpLock.lock()
        defer { warpLock.unlock() }
        applySuppressionLocked(0.0)
        CGWarpMouseCursorPosition(point)
        applySuppressionLocked(0.25)
    }

    private func applySuppressionLocked(_ seconds: Double) {
        let clamped = min(max(seconds, 0.0), 9.5)
        if let setSuppression {
            _ = setSuppression(clamped)
        } else {
            CGEventSource(stateID: .combinedSessionState)?.localEventsSuppressionInterval = clamped
        }
    }

    /// Rebuilds the `IORegistryEntryID -> HIDInputDeviceKind` table from live IOHIDEventSystem services.
    public func refreshDeviceRegistry() {
        guard let createClient, let copyServices, let copyProperty, let getRegistryID,
              let client = createClient(kCFAllocatorDefault) else { return }
        defer { Unmanaged<AnyObject>.fromOpaque(client).release() }
        guard let services = copyServices(client)?.takeRetainedValue() else { return }

        var updated: [UInt64: HIDInputDeviceKind] = [:]
        let count = CFArrayGetCount(services)
        for i in 0..<count {
            guard let rawSvc = CFArrayGetValueAtIndex(services, i) else { continue }
            let svc = UnsafeMutableRawPointer(mutating: rawSvc)
            guard let regNum = getRegistryID(svc)?.takeUnretainedValue() as? NSNumber else { continue }
            let regID = regNum.uint64Value
            guard regID != 0 else { continue }

            let product = (copyProperty(svc, "Product" as CFString)?.takeRetainedValue() as? String) ?? ""
            let builtIn = (copyProperty(svc, "Built-In" as CFString)?.takeRetainedValue() as? Bool)
                ?? (copyProperty(svc, "MT Built-In" as CFString)?.takeRetainedValue() as? Bool)
                ?? false
            let pPage = (copyProperty(svc, "PrimaryUsagePage" as CFString)?.takeRetainedValue() as? Int) ?? 0
            let pUsage = (copyProperty(svc, "PrimaryUsage" as CFString)?.takeRetainedValue() as? Int) ?? 0
            var isDigitizerPad = (pPage == 13 && (pUsage == 12 || pUsage == 5))
            if !isDigitizerPad,
               let pairs = copyProperty(svc, "DeviceUsagePairs" as CFString)?.takeRetainedValue() as? [[String: Any]] {
                isDigitizerPad = pairs.contains {
                    (($0["DeviceUsagePage"] as? Int) == 13) && ([5, 12].contains(($0["DeviceUsage"] as? Int) ?? 0))
                }
            }
            updated[regID] = (isDigitizerPad || product.localizedCaseInsensitiveContains("trackpad"))
                ? (builtIn ? .builtInTrackpad : .externalTrackpad)
                : .nonTrackpad
        }

        cacheLock.lock()
        senderCache = updated
        cacheLock.unlock()
    }

    /// O(1) non-blocking classification inside event taps; unknown hot-plugged devices trigger async rescan off-tap.
    public func classifyDevice(for event: CGEvent) -> HIDInputDeviceKind {
        guard let copyHIDEvent, let getSenderID, let root = copyHIDEvent(event) else { return .noSender }
        defer { Unmanaged<AnyObject>.fromOpaque(root).release() }

        var sender = getSenderID(root)
        if sender == 0 {
            visitHIDTree(root) { node, _ in
                if sender == 0 { sender = getSenderID(node) }
            }
        }
        guard sender != 0 else { return .noSender }

        let now = CFAbsoluteTimeGetCurrent()
        cacheLock.lock()
        if let hit = senderCache[sender] {
            cacheLock.unlock()
            return hit
        }
        let shouldSchedule = !isAsyncScanInFlight && (now - lastAsyncScanTime) > 0.25
        if shouldSchedule {
            isAsyncScanInFlight = true
            lastAsyncScanTime = now
        }
        cacheLock.unlock()

        if shouldSchedule {
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                guard let self else { return }
                self.refreshDeviceRegistry()
                self.cacheLock.lock()
                self.isAsyncScanInFlight = false
                self.cacheLock.unlock()
            }
        }
        return .unknownSender
    }

    public func isZoomGestureEvent(_ event: CGEvent) -> Bool {
        let subtype = event.getIntegerValueField(Self.cgFieldGestureHIDType)
        if subtype == Self.gestureSubtypeZoom
            || subtype == Self.gestureSubtypeZoomToggle
            || subtype == Self.gestureSubtypeSmartMagnify {
            return true
        }
        guard let copyHIDEvent, let root = copyHIDEvent(event) else { return false }
        defer { Unmanaged<AnyObject>.fromOpaque(root).release() }
        var foundZoom = false
        visitHIDTree(root) { _, type in
            if type == Self.kIOHIDEventTypeZoom || type == Self.kIOHIDEventTypeZoomToggle {
                foundZoom = true
            }
        }
        return foundZoom
    }

    public func rewritePointerHIDEvent(on event: CGEvent, transform: AxisTransform, speed: Double) {
        guard let copyHIDEvent, let getFloat, let setFloat, let setHIDEvent,
              let root = copyHIDEvent(event) else { return }
        defer { Unmanaged<AnyObject>.fromOpaque(root).release() }

        var mutated = false
        visitHIDTree(root) { node, type in
            if type == Self.kIOHIDEventTypePointer {
                let x = getFloat(node, Self.kIOHIDEventFieldPointerX)
                let y = getFloat(node, Self.kIOHIDEventFieldPointerY)
                if x != 0 || y != 0 {
                    let out = transform.transformScreenDelta(dx: x, dy: y)
                    setFloat(node, Self.kIOHIDEventFieldPointerX, out.dx * speed)
                    setFloat(node, Self.kIOHIDEventFieldPointerY, out.dy * speed)
                    mutated = true
                }
            }
        }
        if mutated { setHIDEvent(event, root) }
    }

    public func rewriteScrollHIDEvent(on event: CGEvent, transform: AxisTransform, speed: Double) {
        guard let copyHIDEvent, let getFloat, let setFloat, let setHIDEvent,
              let root = copyHIDEvent(event) else { return }
        defer { Unmanaged<AnyObject>.fromOpaque(root).release() }

        var mutated = false
        visitHIDTree(root) { node, type in
            if type == Self.kIOHIDEventTypeScroll {
                let x = getFloat(node, Self.kIOHIDEventFieldScrollX)
                let y = getFloat(node, Self.kIOHIDEventFieldScrollY)
                let out = transform.transformScreenDelta(dx: x, dy: y)
                setFloat(node, Self.kIOHIDEventFieldScrollX, out.dx * speed)
                setFloat(node, Self.kIOHIDEventFieldScrollY, out.dy * speed)
                mutated = true
            }
        }
        if mutated { setHIDEvent(event, root) }
    }

    public func rewriteGestureEvent(
        _ event: CGEvent,
        transform: AxisTransform,
        remapDockSwipes: Bool,
        remapPageSwipes: Bool
    ) {
        let hidSubtype = event.getIntegerValueField(Self.cgFieldGestureHIDType)
        if (hidSubtype == Self.gestureSubtypeDockSwipe && remapDockSwipes)
            || (hidSubtype == Self.gestureSubtypeNavSwipe && remapPageSwipes) {
            let motion = event.getIntegerValueField(Self.cgFieldGestureSwipeMotion)
            let progress = event.getDoubleValueField(Self.cgFieldGestureSwipeProgress)
            if motion == 1 || motion == 2 {
                let mapped = transform.transformDockSwipe(motion: motion, progress: progress)
                event.setIntegerValueField(Self.cgFieldGestureSwipeMotion, value: mapped.motion)
                event.setDoubleValueField(Self.cgFieldGestureSwipeProgress, value: mapped.progress)
            }
            let px = event.getDoubleValueField(Self.cgFieldGestureSwipePositionX)
            let py = event.getDoubleValueField(Self.cgFieldGestureSwipePositionY)
            if px != 0 || py != 0 {
                let out = transform.transformYUpVector(vx: px, vy: py)
                event.setDoubleValueField(Self.cgFieldGestureSwipePositionX, value: out.vx)
                event.setDoubleValueField(Self.cgFieldGestureSwipePositionY, value: out.vy)
            }
        }

        guard let copyHIDEvent, let root = copyHIDEvent(event) else { return }
        defer { Unmanaged<AnyObject>.fromOpaque(root).release() }

        var mutated = false
        visitHIDTree(root) { node, type in
            if type == Self.kIOHIDEventTypeDockSwipe && remapDockSwipes,
               let getInt, let setInt, let getFloat, let setFloat {
                mutated = rewriteHIDSwipeNode(
                    node, keys: (Self.kIOHIDEventFieldDockSwipeMotion, Self.kIOHIDEventFieldDockSwipeProgress,
                                 Self.kIOHIDEventFieldDockSwipePositionX, Self.kIOHIDEventFieldDockSwipePositionY),
                    getInt: getInt, setInt: setInt, getFloat: getFloat, setFloat: setFloat, transform: transform
                ) || mutated
            } else if type == Self.kIOHIDEventTypeNavigationSwipe && remapPageSwipes,
                      let getInt, let setInt, let getFloat, let setFloat {
                mutated = rewriteHIDSwipeNode(
                    node, keys: (Self.kIOHIDEventFieldNavSwipeMotion, Self.kIOHIDEventFieldNavSwipeProgress,
                                 Self.kIOHIDEventFieldNavSwipePositionX, Self.kIOHIDEventFieldNavSwipePositionY),
                    getInt: getInt, setInt: setInt, getFloat: getFloat, setFloat: setFloat, transform: transform
                ) || mutated
            } else if type == Self.kIOHIDEventTypeScroll && remapPageSwipes, let getFloat, let setFloat {
                let x = getFloat(node, Self.kIOHIDEventFieldScrollX)
                let y = getFloat(node, Self.kIOHIDEventFieldScrollY)
                if x != 0 || y != 0 {
                    let out = transform.transformScreenDelta(dx: x, dy: y)
                    setFloat(node, Self.kIOHIDEventFieldScrollX, out.dx)
                    setFloat(node, Self.kIOHIDEventFieldScrollY, out.dy)
                    mutated = true
                }
            }
        }
        if mutated, let setHIDEvent { setHIDEvent(event, root) }
    }

    private func rewriteHIDSwipeNode(
        _ node: UnsafeMutableRawPointer,
        keys: (motion: UInt32, progress: UInt32, posX: UInt32, posY: UInt32),
        getInt: GetIntFn, setInt: SetIntFn, getFloat: GetFloatFn, setFloat: SetFloatFn,
        transform: AxisTransform
    ) -> Bool {
        var changed = false
        let motion = getInt(node, keys.motion)
        let progress = getFloat(node, keys.progress)
        if motion == 1 || motion == 2 {
            let mapped = transform.transformDockSwipe(motion: motion, progress: progress)
            setInt(node, keys.motion, mapped.motion)
            setFloat(node, keys.progress, mapped.progress)
            changed = true
        }
        let px = getFloat(node, keys.posX)
        let py = getFloat(node, keys.posY)
        if px != 0 || py != 0 {
            let out = transform.transformYUpVector(vx: px, vy: py)
            setFloat(node, keys.posX, out.vx)
            setFloat(node, keys.posY, out.vy)
            changed = true
        }
        return changed
    }

    private func visitHIDTree(_ node: UnsafeMutableRawPointer, visitor: (UnsafeMutableRawPointer, UInt32) -> Void) {
        guard let getType else { return }
        visitor(node, getType(node))
        guard let getChildren, let children = getChildren(node)?.takeUnretainedValue() else { return }
        let count = CFArrayGetCount(children)
        for i in 0..<count {
            if let child = CFArrayGetValueAtIndex(children, i) {
                visitHIDTree(UnsafeMutableRawPointer(mutating: child), visitor: visitor)
            }
        }
    }
}
