import MacPrefCore
import SwiftUI
import AppKit

@main
struct MacPrefApplication: App {
    @NSApplicationDelegateAdaptor(ApplicationDelegate.self) private var delegate
    @StateObject private var model = AppState()
    var body: some Scene {
        Window(L10n.tr("MacPref"), id: "main") {
            WorkspaceView().environmentObject(model).environment(\.locale, L10n.locale)
                .preferredColorScheme(model.environment.fixture ? model.previewScheme : nil)
        }
            .windowToolbarStyle(.unified)
            .defaultSize(width: 1080, height: 700)
            .windowResizability(.contentMinSize)
            .commands {
                WorkspaceCommands(model: model)
                if model.environment.fixture {
                    CommandMenu(L10n.tr("预览检查")) {
                        Button(L10n.tr("浅色外观")) { model.previewScheme = .light }
                        Button(L10n.tr("深色外观")) { model.previewScheme = .dark }
                        Divider()
                        Button(L10n.tr("默认窗口")) { NSApp.keyWindow?.setContentSize(NSSize(width: 1080, height: 700)) }
                        Button(L10n.tr("最小窗口")) { NSApp.keyWindow?.setContentSize(NSSize(width: 780, height: 530)) }
                    }
                }
            }
        Settings {
            AppSettingsView().environmentObject(model).environment(\.locale, L10n.locale)
                .preferredColorScheme(model.environment.fixture ? model.previewScheme : nil)
        }
    }
}

private final class ApplicationDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        // AppKit adds Help search automatically when no Help menu is set.
        (notification.object as? NSApplication)?.helpMenu = NSMenu()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NotificationCenter.default.addObserver(self, selector: #selector(menuItemAdded(_:)),
                                               name: NSMenu.didAddItemNotification, object: nil)
        hideEmptyHelpMenu()
    }

    @objc private func menuItemAdded(_ notification: Notification) {
        guard let menu = notification.object as? NSMenu, menu === NSApp.mainMenu else { return }
        hideEmptyHelpMenu()
    }

    private func hideEmptyHelpMenu() {
        DispatchQueue.main.async {
            // SwiftUI leaves the empty Help command group at the end of the menu bar.
            guard let app = NSApp, let item = app.mainMenu?.items.last,
                  let menu = item.submenu, menu.numberOfItems == 0, menu !== app.windowsMenu else { return }
            item.isHidden = true
        }
    }
}
