import Foundation
import Observation

#if !APPSTORE
import Sparkle

/// Auto-updates via Sparkle. Checks the appcast at launch and daily (Info.plist) and asks before
/// installing, unless automatic installs are on; "Check for Updates…" checks on demand.
@MainActor
@Observable
final class Updater {
    @ObservationIgnored private var controller: SPUStandardUpdaterController?
    @ObservationIgnored private var observation: NSKeyValueObservation?
    private(set) var canCheckForUpdates = false
    /// Mirrors of Sparkle's own settings (it stores them in the app's preferences).
    private(set) var checksAutomatically = true
    private(set) var installsAutomatically = false

    /// Only real, bundled builds with a feed URL update themselves (not debug/demo runs).
    var isAvailable: Bool { controller != nil }

    func start() {
        guard Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") != nil,
              Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") != nil else { return }
        let controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: nil,
                                                      userDriverDelegate: nil)
        // The feed is the one in Info.plist, inside the signed app. Sparkle would prefer an
        // address written in the preferences, which any program of the user can change: it is
        // removed before the updater starts.
        controller.updater.clearFeedURLFromUserDefaults()
        controller.startUpdater()
        self.controller = controller
        observation = controller.updater.observe(\.canCheckForUpdates, options: [.initial, .new]) { [weak self] updater, _ in
            let can = updater.canCheckForUpdates
            Task { @MainActor in self?.canCheckForUpdates = can }
        }
        checksAutomatically = controller.updater.automaticallyChecksForUpdates
        installsAutomatically = controller.updater.automaticallyDownloadsUpdates
        // Besides the daily schedule, look once at every launch: an app opened after a few days
        // off (or just reinstalled) hears about a new version right away. Silent when up to date.
        if checksAutomatically {
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
                self?.controller?.updater.checkForUpdatesInBackground()
            }
        }
    }

    /// Off: Voilà only looks for a new version when asked to.
    func setChecksAutomatically(_ on: Bool) {
        controller?.updater.automaticallyChecksForUpdates = on
        checksAutomatically = on
    }

    /// On: a new version is downloaded quietly and installed when Voilà quits, without asking.
    func setInstallsAutomatically(_ on: Bool) {
        controller?.updater.automaticallyDownloadsUpdates = on
        installsAutomatically = controller?.updater.automaticallyDownloadsUpdates ?? on
    }

    func checkForUpdates() {
        controller?.checkForUpdates(nil)
    }
}

#else

/// The Mac App Store build: the store delivers updates, so there is no updater. `isAvailable`
/// is false, which hides "Check for Updates…" and the update settings.
@MainActor
@Observable
final class Updater {
    let canCheckForUpdates = false
    let checksAutomatically = false
    let installsAutomatically = false
    var isAvailable: Bool { false }

    func start() {}
    func setChecksAutomatically(_ on: Bool) {}
    func setInstallsAutomatically(_ on: Bool) {}
    func checkForUpdates() {}
}

#endif
