import AppKit
import Foundation
import SpinMacCore

extension SpinCoordinator {
    // MARK: - Software Updates

    public func checkForUpdates(manual: Bool) {
        switch updateState {
        case .downloading:
            if manual { isUpdateSheetPresented = true }
            return
        case .readyToInstall:
            if manual { isUpdateSheetPresented = true }
            return
        default:
            break
        }

        updateCheckTask?.cancel()
        if manual {
            updateState = .checking
        }

        let current = currentAppVersion
        let checker = updateChecker
        updateCheckTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let outcome = try await checker.check(currentVersion: current)
                guard !Task.isCancelled else { return }
                self.lastUpdateCheckTimestamp = Date().timeIntervalSince1970
                self.savePreferences()

                switch outcome {
                case .updateAvailable(let manifest, let source):
                    if manual, self.skippedUpdateVersion == manifest.version {
                        self.skippedUpdateVersion = nil
                    }
                    self.updateState = .available(manifest: manifest, source: source)
                    if manual {
                        self.isUpdateSheetPresented = true
                    }
                case .upToDate:
                    self.updateState = .upToDate(checkedAt: Date())
                }
            } catch {
                guard !Task.isCancelled else { return }
                if manual {
                    self.updateState = .failed(
                        message: self.localizedUpdateError(error),
                        manifest: nil,
                        source: nil
                    )
                }
            }
        }
    }

    public func downloadAvailableUpdate() {
        guard let manifest = detectedUpdateManifest else { return }
        let source = detectedUpdateSource ?? .githubRaw
        let initialChannel: DownloadChannel = (source == .chinaMirror || source == .jsDelivr) ? .mirror : .github

        updateDownloadTask?.cancel()
        updateState = .downloading(
            manifest: manifest,
            source: source,
            progress: DownloadProgressSnapshot(
                channel: initialChannel,
                fractionCompleted: 0,
                bytesReceived: 0,
                totalBytes: manifest.sizeBytes ?? 0
            )
        )

        let downloader = updateDownloader
        updateDownloadTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let dmgURL = try await downloader.downloadVerifiedDMG(
                    for: manifest,
                    winningSource: source,
                    onProgress: { [weak self] snapshot in
                        Task { @MainActor [weak self] in
                            guard let self else { return }
                            if case .downloading = self.updateState {
                                self.updateState = .downloading(
                                    manifest: manifest,
                                    source: source,
                                    progress: snapshot
                                )
                            }
                        }
                    }
                )
                guard !Task.isCancelled else { return }
                self.updateState = .readyToInstall(manifest: manifest, source: source, dmgURL: dmgURL)
                NSWorkspace.shared.open(dmgURL)
            } catch UpdateEngineError.cancelled {
                self.updateState = .available(manifest: manifest, source: source)
            } catch {
                guard !Task.isCancelled else { return }
                self.updateState = .failed(
                    message: self.localizedUpdateError(error),
                    manifest: manifest,
                    source: source
                )
            }
        }
    }

    public func cancelUpdateDownload() {
        let manifest = detectedUpdateManifest
        let source = detectedUpdateSource ?? .githubRaw
        updateDownloadTask?.cancel()
        updateDownloadTask = nil
        let downloader = updateDownloader
        Task { await downloader.cancel() }
        if let manifest {
            updateState = .available(manifest: manifest, source: source)
        } else {
            updateState = .idle
        }
    }

    public func openDownloadedDMG(_ url: URL) {
        NSWorkspace.shared.open(url)
    }

    public func openReleasePage() {
        let url = detectedUpdateManifest?.releaseUrl
            ?? URL(string: "https://github.com/BobbyCats/SpinMac/releases/latest")!
        NSWorkspace.shared.open(url)
    }

    public func skipAvailableUpdate() {
        if let manifest = detectedUpdateManifest {
            skippedUpdateVersion = manifest.version
        }
        isUpdateSheetPresented = false
    }

    func scheduleBackgroundUpdateCheckIfNeeded(delaySeconds: Double) {
        guard autoCheckUpdates else { return }
        if detectedUpdateManifest != nil { return }
        let now = Date().timeIntervalSince1970
        if let last = lastUpdateCheckTimestamp, now - last < Self.autoCheckIntervalSeconds {
            return
        }
        updateCheckTask?.cancel()
        updateCheckTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delaySeconds))
            guard !Task.isCancelled, let self, self.autoCheckUpdates else { return }
            self.checkForUpdates(manual: false)
        }
    }

    func localizedUpdateError(_ error: Error) -> String {
        if let engineError = error as? UpdateEngineError {
            switch engineError {
            case .checksumMismatch:
                return l10n.t("update.error.checksum")
            case .allSourcesFailed, .invalidManifest, .untrustedURL, .httpStatus:
                return l10n.t("update.error.allSources")
            case .cancelled:
                return ""
            }
        }
        return l10n.t("update.error.generic", error.localizedDescription)
    }
}
