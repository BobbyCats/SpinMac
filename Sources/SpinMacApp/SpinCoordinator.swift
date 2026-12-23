import AppKit
import Foundation
import KeyboardShortcuts
import Observation
import ServiceManagement
import SpinMacCore

public enum UpdateUIState: Equatable, Sendable {
    case idle
    case checking
    case upToDate(checkedAt: Date)
    case available(manifest: ReleaseManifest, source: UpdateSourceKind)
    case downloading(manifest: ReleaseManifest, source: UpdateSourceKind, progress: DownloadProgressSnapshot)
    case readyToInstall(manifest: ReleaseManifest, source: UpdateSourceKind, dmgURL: URL)
    case failed(message: String, manifest: ReleaseManifest?, source: UpdateSourceKind?)
}

@MainActor
@Observable
public final class SpinCoordinator {
    // MARK: - Single Source of Truth
    public private(set) var displays: [DisplayDescriptor] = []
    public private(set) var selectedDisplayID: CGDirectDisplayID = CGMainDisplayID()
    public private(set) var preferredDisplayKey: String?
    public private(set) var currentAngle: SpinAngle = .deg0
    public private(set) var permissions: PermissionStatus = PermissionsManager.currentStatus()
    public private(set) var statusError: SpinMacError?
    public private(set) var displayShortcutLabel: String = "⌥⇧S"

    // MARK: - Software Update State (Zero-Polling, 0.0% Idle CPU)
    public internal(set) var updateState: UpdateUIState = .idle
    public var isUpdateSheetPresented: Bool = false

    // MARK: - Persisted Preferences
    public var preferredVerticalAngle: SpinAngle {
        didSet { savePreferences() }
    }
    public var trackpadMode: TrackpadMode {
        didSet {
            savePreferences()
            syncTrackpadEngine()
        }
    }
    public var independentTrackpadAngle: SpinAngle {
        didSet {
            savePreferences()
            syncTrackpadEngine()
        }
    }
    public var safetyRollbackEnabled: Bool {
        didSet { savePreferences() }
    }
    public var language: AppLanguage {
        didSet { savePreferences() }
    }
    public var trackpadConfig: TrackpadConfig {
        didSet {
            savePreferences()
            syncTrackpadEngine()
        }
    }
    public var autoCheckUpdates: Bool {
        didSet {
            savePreferences()
            if autoCheckUpdates {
                scheduleBackgroundUpdateCheckIfNeeded(delaySeconds: 1.5)
            }
        }
    }
    public var skippedUpdateVersion: String? {
        didSet { savePreferences() }
    }
    public var launchAtLogin: Bool {
        didSet { applyLaunchAtLogin() }
    }

    // MARK: - Revert HUD State (Bound to Target Physical Display)
    public private(set) var pendingRevert: PendingRevertState?
    public private(set) var pendingRevertCountdown: Int = 10

    // MARK: - Calibration Feed (isolated from Popover/General/Trackpad views)
    public let calibrationFeed = CalibrationFeed()

    // MARK: - Engines
    private let displayEngine = DisplayEngine()
    private let trackpadEngine = TrackpadEngine()
    let updateChecker = UpdateChecker()
    let updateDownloader = UpdateDownloader()
    var lastUpdateCheckTimestamp: TimeInterval?
    var updateCheckTask: Task<Void, Never>?
    var updateDownloadTask: Task<Void, Never>?
    static let autoCheckIntervalSeconds: TimeInterval = 24 * 60 * 60
    private var revertTimer: Timer?
    private var permissionPollTimer: Timer?
    private var pendingRefreshTask: Task<Void, Never>?
    private var revertHUD: RevertHUDPanelController?
    private var shortcutObserver: NSObjectProtocol?
    private var wakeObserver: NSObjectProtocol?

    public var multitouchMonitor: MultitouchMonitor {
        trackpadEngine.multitouchMonitor
    }

    public var l10n: L10n {
        L10n(language: language)
    }

    public var currentAppVersion: SemanticVersion {
        SemanticVersion.currentAppVersion()
    }

    public var currentAppBuild: String {
        SemanticVersion.currentAppBuild()
    }

    public var detectedUpdateManifest: ReleaseManifest? {
        switch updateState {
        case .available(let manifest, _),
             .downloading(let manifest, _, _),
             .readyToInstall(let manifest, _, _):
            return manifest
        case .failed(_, let manifest, _):
            return manifest
        case .idle, .checking, .upToDate:
            return nil
        }
    }

    public var detectedUpdateSource: UpdateSourceKind? {
        switch updateState {
        case .available(_, let source),
             .downloading(_, let source, _),
             .readyToInstall(_, let source, _):
            return source
        case .failed(_, _, let source):
            return source
        case .idle, .checking, .upToDate:
            return nil
        }
    }

    /// True when an unskipped newer version is ready to surface gently in the Popover / tray menu.
    public var hasVisibleUpdateBadge: Bool {
        guard let manifest = detectedUpdateManifest else { return false }
        return skippedUpdateVersion != manifest.version
    }

    public init() {
        let loaded = PreferencesStore.load()
        self.preferredVerticalAngle = loaded.preferredVerticalAngle
        self.trackpadMode = loaded.trackpadMode
        self.independentTrackpadAngle = loaded.independentTrackpadAngle
        self.safetyRollbackEnabled = loaded.safetyRollbackEnabled
        self.language = loaded.language
        self.trackpadConfig = loaded.trackpadConfig
        self.autoCheckUpdates = loaded.autoCheckUpdates
        self.skippedUpdateVersion = loaded.skippedUpdateVersion
        self.lastUpdateCheckTimestamp = loaded.lastUpdateCheckTimestamp
        self.preferredDisplayKey = loaded.preferredDisplayKey
        self.launchAtLogin = SMAppService.mainApp.status == .enabled

        calibrationFeed.attach(to: self)
        refreshDisplays()
        configureSystemObservers()
        configureGlobalShortcuts()
        syncTrackpadEngine()
        updatePermissionPollingState()
        scheduleBackgroundUpdateCheckIfNeeded(delaySeconds: 5.0)
    }

    // MARK: - Derived State

    public var selectedDisplay: DisplayDescriptor? {
        displays.first(where: { $0.id == selectedDisplayID })
            ?? DisplayTopology.resolveTargetDisplay(in: displays, preferredKey: preferredDisplayKey)
    }

    public var builtInDisplay: DisplayDescriptor? {
        displays.first(where: \.isBuiltIn)
    }

    public var isSelectedDisplayBuiltIn: Bool {
        selectedDisplay?.isBuiltIn ?? true
    }

    public var effectiveTrackpadAngle: SpinAngle {
        DisplayTopology.resolveEffectiveTrackpadAngle(
            displays: displays,
            selectedDisplay: selectedDisplay,
            fallbackDisplayAngle: currentAngle,
            mode: trackpadMode,
            independentAngle: independentTrackpadAngle,
            scope: trackpadConfig.scope
        )
    }

    /// True if ANY connected display or the trackpad is actively rotated/transformed.
    public var isAnyRotationActive: Bool {
        DisplayTopology.isAnyRotationActive(
            displays: displays,
            fallbackDisplayAngle: currentAngle,
            trackpadMode: trackpadMode,
            effectiveTrackpadAngle: effectiveTrackpadAngle,
            hasAxisOverrides: trackpadConfig.hasAxisOverrides
        )
    }

    public var needsTrackpadPermissions: Bool {
        trackpadMode != .off && !permissions.allGranted
    }

    // MARK: - Actions

    public func refreshDisplays() {
        let list = displayEngine.listDisplays()
        displays = list

        if let resolved = DisplayTopology.resolveTargetDisplay(in: list, preferredKey: preferredDisplayKey) {
            selectedDisplayID = resolved.id
            currentAngle = resolved.currentAngle
        }

        if let pending = pendingRevert {
            if let onlineID = pending.resolvedOnlineDisplayID(in: list) {
                revertHUD?.recenterIfVisible(for: onlineID)
            } else {
                cancelRevertHUD()
            }
        }

        syncTrackpadEngine()
    }

    public func selectDisplay(_ id: CGDirectDisplayID) {
        guard let target = displays.first(where: { $0.id == id }) else { return }
        selectedDisplayID = target.id
        currentAngle = target.currentAngle
        statusError = nil
        if preferredDisplayKey != target.persistentKey {
            preferredDisplayKey = target.persistentKey
            savePreferences()
        }
        syncTrackpadEngine()
    }

    public func toggleQuickPortrait() {
        let target: SpinAngle = (currentAngle == .deg0) ? preferredVerticalAngle : .deg0
        applyDisplayRotation(to: target, allowSafetyHUD: target != .deg0)
    }

    public func cycleTrackpadMode() {
        switch trackpadMode {
        case .linked: trackpadMode = .independent
        case .independent: trackpadMode = .off
        case .off: trackpadMode = .linked
        }
    }

    public func applyDisplayRotation(
        to target: SpinAngle,
        on explicitDisplayID: CGDirectDisplayID? = nil,
        allowSafetyHUD: Bool = true
    ) {
        let targetDescriptor: DisplayDescriptor?
        if let explicitDisplayID {
            targetDescriptor = displays.first(where: { $0.id == explicitDisplayID })
        } else {
            targetDescriptor = selectedDisplay
        }

        let targetDisplayID = targetDescriptor?.id ?? CGMainDisplayID()
        let previous = targetDescriptor?.currentAngle
            ?? (targetDisplayID == selectedDisplayID
                ? currentAngle
                : displayEngine.currentOrientation(displayID: targetDisplayID))

        cancelRevertHUD()
        guard target != previous else { return }

        let ok = displayEngine.setOrientation(target, for: targetDisplayID)
        if !ok {
            statusError = .displayRotationUnsupported
            return
        }

        statusError = nil
        displays = DisplayTopology.applyingOptimisticAngle(target, for: targetDisplayID, in: displays)
        if targetDisplayID == selectedDisplay?.id || explicitDisplayID == nil {
            currentAngle = target
        }
        scheduleDisplayRefresh()
        syncTrackpadEngine()

        if allowSafetyHUD && safetyRollbackEnabled && target != .deg0 {
            let key = targetDescriptor?.persistentKey
                ?? DisplayEngine.persistentHardwareKey(
                    for: targetDisplayID,
                    isBuiltIn: CGDisplayIsBuiltin(targetDisplayID) != 0
                )
            startRevertHUD(
                PendingRevertState(
                    displayID: targetDisplayID,
                    persistentKey: key,
                    previousAngle: previous,
                    newAngle: target
                )
            )
        }
    }

    public func applyIndependentTrackpadAngle(_ angle: SpinAngle) {
        if trackpadMode != .independent {
            trackpadMode = .independent
        }
        independentTrackpadAngle = angle
    }

    public func confirmPendingRotation() {
        cancelRevertHUD()
    }

    public func revertPendingRotation() {
        guard let pending = pendingRevert else { return }
        let resolvedID = pending.resolvedOnlineDisplayID(in: displays) ?? pending.displayID
        cancelRevertHUD()
        applyDisplayRotation(to: pending.previousAngle, on: resolvedID, allowSafetyHUD: false)
    }

    public func refreshPermissions() {
        let updated = PermissionsManager.currentStatus()
        guard updated != permissions else { return }
        permissions = updated
        if updated.allGranted {
            stopPermissionPolling()
            syncTrackpadEngine()
        } else {
            updatePermissionPollingState()
        }
    }

    public func refreshTrackpadDevices() {
        trackpadEngine.refreshDevices()
    }

    public func refreshShortcutDisplay() {
        displayShortcutLabel = KeyboardShortcuts.getShortcut(for: .toggleDisplayRotation)?.description ?? "—"
    }

    public func shutdownCleanly() {
        pendingRefreshTask?.cancel()
        pendingRefreshTask = nil
        updateCheckTask?.cancel()
        updateCheckTask = nil
        updateDownloadTask?.cancel()
        updateDownloadTask = nil
        let downloader = updateDownloader
        Task { await downloader.cancel() }
        cancelRevertHUD()
        stopPermissionPolling()
        calibrationFeed.endPreview()
        if let shortcutObserver {
            NotificationCenter.default.removeObserver(shortcutObserver)
            self.shortcutObserver = nil
        }
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
            self.wakeObserver = nil
        }
        displayEngine.stopObservingReconfiguration()
        trackpadEngine.stop()
        multitouchMonitor.stopAll()
    }

    // MARK: - Private

    private func configureSystemObservers() {
        displayEngine.startObservingReconfiguration { [weak self] in
            Task { @MainActor [weak self] in
                self?.refreshDisplays()
            }
        }

        shortcutObserver = NotificationCenter.default.addObserver(
            forName: Notification.Name("KeyboardShortcuts_shortcutByNameDidChange"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshShortcutDisplay()
            }
        }

        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshDisplays()
                self?.refreshTrackpadDevices()
                self?.scheduleBackgroundUpdateCheckIfNeeded(delaySeconds: 8.0)
            }
        }
    }

    private func configureGlobalShortcuts() {
        refreshShortcutDisplay()
        KeyboardShortcuts.onKeyUp(for: .toggleDisplayRotation) { [weak self] in
            Task { @MainActor [weak self] in
                self?.toggleQuickPortrait()
            }
        }
        KeyboardShortcuts.onKeyUp(for: .cycleTrackpadMode) { [weak self] in
            Task { @MainActor [weak self] in
                self?.cycleTrackpadMode()
            }
        }
    }

    private func syncTrackpadEngine() {
        var effective = trackpadConfig
        effective.enabled = (trackpadMode != .off)
        effective.angle = effectiveTrackpadAngle
        trackpadEngine.updateConfig(effective)
        updatePermissionPollingState()
    }

    private func scheduleDisplayRefresh() {
        pendingRefreshTask?.cancel()
        pendingRefreshTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(320))
            guard !Task.isCancelled else { return }
            self?.refreshDisplays()
        }
    }

    private func updatePermissionPollingState() {
        if permissions.allGranted || trackpadMode == .off {
            stopPermissionPolling()
            return
        }
        guard permissionPollTimer == nil else { return }
        permissionPollTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshPermissions()
            }
        }
    }

    private func stopPermissionPolling() {
        permissionPollTimer?.invalidate()
        permissionPollTimer = nil
    }

    private func startRevertHUD(_ state: PendingRevertState) {
        pendingRevert = state
        pendingRevertCountdown = 10

        let hud = RevertHUDPanelController(
            newAngle: state.newAngle,
            displayID: state.displayID,
            coordinator: self,
            onConfirm: { [weak self] in self?.confirmPendingRotation() },
            onRevert: { [weak self] in self?.revertPendingRotation() }
        )
        revertHUD = hud
        hud.show()

        revertTimer?.invalidate()
        revertTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.pendingRevertCountdown <= 1 {
                    self.revertPendingRotation()
                } else {
                    self.pendingRevertCountdown -= 1
                }
            }
        }
    }

    private func cancelRevertHUD() {
        revertTimer?.invalidate()
        revertTimer = nil
        pendingRevert = nil
        revertHUD?.close()
        revertHUD = nil
    }

    private func applyLaunchAtLogin() {
        do {
            if launchAtLogin {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            if case .launchAtLoginFailed = statusError {
                statusError = nil
            }
        } catch {
            statusError = .launchAtLoginFailed(error.localizedDescription)
        }
    }

    func savePreferences() {
        var prefs = SpinMacPreferences()
        prefs.preferredVerticalAngle = preferredVerticalAngle
        prefs.trackpadMode = trackpadMode
        prefs.independentTrackpadAngle = independentTrackpadAngle
        prefs.safetyRollbackEnabled = safetyRollbackEnabled
        prefs.language = language
        prefs.trackpadConfig = trackpadConfig
        prefs.autoCheckUpdates = autoCheckUpdates
        prefs.skippedUpdateVersion = skippedUpdateVersion
        prefs.lastUpdateCheckTimestamp = lastUpdateCheckTimestamp
        prefs.preferredDisplayKey = preferredDisplayKey
        PreferencesStore.save(prefs)
    }
}
