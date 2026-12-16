import CMultitouch
import CoreGraphics
import Foundation

/// On-demand MultitouchSupport monitor used strictly while the Calibration preview canvas is open.
public final class MultitouchMonitor: @unchecked Sendable {
    private final class CallbackBox: @unchecked Sendable {
        private let lock = NSLock()
        weak var owner: MultitouchMonitor?
        init(_ owner: MultitouchMonitor) { self.owner = owner }
        func currentOwner() -> MultitouchMonitor? {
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
    private let previewLock = NSLock()
    private var activeTokens: Set<UUID> = []
    private var isRunning = false
    private var livePreviewEnabled = false
    private var callbackBoxPtr: UnsafeMutableRawPointer?

    private var _onLiveFrame: (@Sendable (_ isBuiltIn: Bool, _ fingers: [(id: Int32, rawYDown: CGPoint)]) -> Void)?
    public var onLiveFrame: (@Sendable (_ isBuiltIn: Bool, _ fingers: [(id: Int32, rawYDown: CGPoint)]) -> Void)? {
        get {
            previewLock.lock()
            defer { previewLock.unlock() }
            return _onLiveFrame
        }
        set {
            previewLock.lock()
            _onLiveFrame = newValue
            previewLock.unlock()
        }
    }

    public init() {}

    deinit {
        stopAll()
    }

    @discardableResult
    public func acquireMonitoring() -> UUID {
        let token = UUID()
        lock.lock()
        defer { lock.unlock() }
        activeTokens.insert(token)
        if !isRunning {
            let ptr = ensureBoxLocked()
            isRunning = sm_mt_start(Self.cCallback, ptr)
        }
        return token
    }

    public func releaseMonitoring(_ token: UUID) {
        lock.lock()
        defer { lock.unlock() }
        activeTokens.remove(token)
        if activeTokens.isEmpty && isRunning {
            isRunning = false
            sm_mt_stop()
        }
    }

    public func refreshDevicesIfRunning() {
        lock.lock()
        defer { lock.unlock() }
        guard isRunning else { return }
        isRunning = sm_mt_start(Self.cCallback, ensureBoxLocked())
    }

    public func setLivePreviewEnabled(_ enabled: Bool) {
        previewLock.lock()
        livePreviewEnabled = enabled
        previewLock.unlock()
    }

    public func stopAll() {
        previewLock.lock()
        livePreviewEnabled = false
        previewLock.unlock()

        lock.lock()
        activeTokens.removeAll()
        let wasRunning = isRunning
        isRunning = false
        let ptr = callbackBoxPtr
        callbackBoxPtr = nil
        lock.unlock()

        if wasRunning {
            sm_mt_stop()
        }
        if let ptr {
            let box = Unmanaged<CallbackBox>.fromOpaque(ptr).takeRetainedValue()
            box.detach()
        }
    }

    public var isMonitoringActive: Bool {
        lock.lock()
        defer { lock.unlock() }
        return isRunning
    }

    private func ensureBoxLocked() -> UnsafeMutableRawPointer {
        if let existing = callbackBoxPtr { return existing }
        let ptr = Unmanaged.passRetained(CallbackBox(self)).toOpaque()
        callbackBoxPtr = ptr
        return ptr
    }

    private func handleFrame(_ frame: SMMultitouchFrame) {
        previewLock.lock()
        let callback = livePreviewEnabled ? _onLiveFrame : nil
        previewLock.unlock()
        guard let callback else { return }

        var pts: [(id: Int32, rawYDown: CGPoint)] = []
        withUnsafeBytes(of: frame.fingers) { raw in
            let typed = raw.bindMemory(to: SMMultitouchFinger.self)
            let safeCount = min(max(Int(frame.fingerCount), 0), typed.count)
            pts.reserveCapacity(safeCount)
            for i in 0..<safeCount {
                let f = typed[i]
                pts.append((id: f.identifier, rawYDown: CGPoint(x: Double(f.normX), y: 1.0 - Double(f.normY))))
            }
        }
        callback(frame.isBuiltIn, pts)
    }

    private static let cCallback: SMMultitouchFrameCallback = { framePtr, context in
        guard let framePtr, let context else { return }
        let box = Unmanaged<CallbackBox>.fromOpaque(context).takeUnretainedValue()
        box.currentOwner()?.handleFrame(framePtr.pointee)
    }
}
