#if MOCHI_SPARKLE
import AppKit
import Sparkle

/// Created only by the installed menu-bar app. Hook callbacks never start an updater.
@MainActor
final class Updates: NSObject, SPUUpdaterDelegate, @preconcurrency SPUStandardUserDriverDelegate, NSMenuItemValidation {
    private lazy var controller = SPUStandardUpdaterController(
        startingUpdater: false, updaterDelegate: self, userDriverDelegate: self)
    private var available: String?
    private let sourceBuild = Bundle.main.object(forInfoDictionaryKey: "MochiChannel") as? String != "release"

    func start() { controller.startUpdater() }

    func addReminder(to menu: NSMenu) {
        guard let version = available, controller.updater.automaticallyChecksForUpdates else { return }
        let title = sourceBuild ? L("Mochi \(version) 可用…", "Mochi \(version) Available…")
                                : L("更新至 \(version)…", "Update to \(version)…")
        let item = menu.addItem(withTitle: title, action: #selector(check), keyEquivalent: "")
        item.target = self
        item.image = NSImage(systemSymbolName: "arrow.down.circle", accessibilityDescription: nil)
    }

    func addSettings(to menu: NSMenu) {
        menu.addItem(.separator())
        let check = menu.addItem(withTitle: L("检查更新…", "Check for Updates…"), action: #selector(self.check), keyEquivalent: "")
        check.target = self
        let automatic = menu.addItem(withTitle: L("自动检查更新", "Automatically Check for Updates"),
                                     action: #selector(toggleAutomatic), keyEquivalent: "")
        automatic.target = self
        automatic.state = controller.updater.automaticallyChecksForUpdates ? .on : .off
        automatic.toolTip = L("每天检查一次。安装前会征求你的同意。", "Checks daily. You decide when to install.")
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        menuItem.action != #selector(check) || controller.updater.canCheckForUpdates
    }

    @objc private func toggleAutomatic() {
        controller.updater.automaticallyChecksForUpdates.toggle()
    }

    @objc private func check() {
        guard controller.updater.canCheckForUpdates else { return }
        NSApp.activate(ignoringOtherApps: true)
        if sourceBuild {
            let prompt = NSAlert()
            prompt.messageText = L("你正在使用自编译版 Mochi", "You built this copy of Mochi")
            prompt.informativeText = L("你可以从源码重新编译，也可以查看官方更新。只有选择安装后，官方发行版才会替换当前应用。源码文件会保留。",
                                       "Build the latest source yourself, or review the official update. Installing it replaces this app with the official build. Your source files stay intact.")
            prompt.addButton(withTitle: L("查看官方更新", "Review Official Update"))
            prompt.addButton(withTitle: L("查看源码", "View Source"))
            prompt.addButton(withTitle: L("取消", "Cancel")).keyEquivalent = "\u{1b}"
            let choice = prompt.runModal()
            if choice == .alertSecondButtonReturn,
               let repo = Bundle.main.object(forInfoDictionaryKey: "MochiRepository") as? String,
               let url = URL(string: "https://github.com/\(repo)/releases/latest") { NSWorkspace.shared.open(url) }
            guard choice == .alertFirstButtonReturn, controller.updater.canCheckForUpdates else { return }
        }
        controller.checkForUpdates(nil)
    }

    // Fail closed also if the framework ever falls back to an unsigned feed.
    func updater(_ updater: SPUUpdater, shouldProceedWithUpdate item: SUAppcastItem, updateCheck: SPUUpdateCheck) throws {
        guard item.signingValidationStatus == .succeeded else {
            throw NSError(domain: "Mochi.Updates", code: 1, userInfo: [
                NSLocalizedDescriptionKey: L("无法验证更新清单的签名。", "Could not verify the update feed signature.")
            ])
        }
    }

    // A scheduled check may add one item the next time the menu opens. Never
    // interrupt work or change the face or badges reserved for agent activity.
    var supportsGentleScheduledUpdateReminders: Bool { true }
    func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem,
                                                              andInImmediateFocus immediateFocus: Bool) -> Bool { false }
    func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem,
                                                  state: SPUUserUpdateState) {
        if !handleShowingUpdate { available = update.displayVersionString }
    }
    func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) { available = nil }
    func standardUserDriverWillFinishUpdateSession() { available = nil }
}
#endif
