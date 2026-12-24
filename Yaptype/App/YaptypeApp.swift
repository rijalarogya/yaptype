import AppKit
import SwiftUI

@main
struct YaptypeApp: App {
    @NSApplicationDelegateAdaptor(YaptypeAppDelegate.self) private var appDelegate
    @StateObject private var settings = AppSettings.shared
    @StateObject private var pipeline = DictationPipeline.shared
    @StateObject private var permissions = PermissionService.shared
    @StateObject private var models = ModelManager.shared
    @StateObject private var history = HistoryStore.shared
    @StateObject private var rewrite = RewriteService.shared
    @StateObject private var transcription = TranscriptionService.shared
    @StateObject private var navigation = AppNavigation.shared
    @StateObject private var notes = NoteTakerService.shared
    @StateObject private var files = FileTranscriptionService.shared

    var body: some Scene {
        Window("Yaptype", id: YaptypeWindows.id) {
            RootView()
                .environmentObject(settings)
                .environmentObject(pipeline)
                .environmentObject(permissions)
                .environmentObject(models)
                .environmentObject(history)
                .environmentObject(rewrite)
                .environmentObject(transcription)
                .environmentObject(navigation)
                .environmentObject(notes)
                .environmentObject(files)
                .preferredColorScheme(.light)
                .frame(minWidth: 980, minHeight: 640)
        }
        .windowResizability(.contentMinSize)
        .defaultSize(width: 1180, height: 760)
        .commands {
            CommandGroup(replacing: .newItem) {}
        }

        MenuBarExtra {
            MenuBarView()
                .environmentObject(settings)
                .environmentObject(pipeline)
                .environmentObject(permissions)
                .environmentObject(models)
                .environmentObject(history)
                .environmentObject(rewrite)
                .environmentObject(transcription)
                .environmentObject(navigation)
                .environmentObject(notes)
                .environmentObject(files)
        } label: {
            MenuBarLabel(systemImage: menuIcon)
        }
        .menuBarExtraStyle(.menu)

        Settings {
            SettingsView()
                .environmentObject(settings)
                .environmentObject(pipeline)
                .environmentObject(permissions)
                .environmentObject(models)
                .environmentObject(history)
                .environmentObject(rewrite)
                .environmentObject(transcription)
                .environmentObject(navigation)
                .environmentObject(notes)
                .environmentObject(files)
                .preferredColorScheme(.light)
                .frame(width: 760, height: 560)
        }
    }

    private var menuIcon: String {
        switch pipeline.phase {
        case .recording: "waveform.circle.fill"
        case .preparing, .transcribing, .rewriting, .inserting: "ellipsis.circle.fill"
        case .error: "exclamationmark.circle.fill"
        case .idle: "mic.circle.fill"
        }
    }
}

@MainActor
final class YaptypeAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        guard NSClassFromString("XCTestCase") == nil else { return }
        if AppInstaller.relocateToApplicationsIfNeeded() {
            return
        }

        PermissionService.shared.refresh()
        ModelManager.shared.refreshInstalled()
        RewriteService.shared.refreshAvailability()
        DictationPipeline.shared.start()

        NSApp.setActivationPolicy(.regular)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            YaptypeWindows.requestOpen()
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        YaptypeWindows.requestOpen()
        return false
    }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        let item = NSMenuItem(
            title: "Open Yaptype",
            action: #selector(openFromDockMenu),
            keyEquivalent: ""
        )
        item.target = self
        menu.addItem(item)
        return menu
    }

    @objc private func openFromDockMenu() {
        YaptypeWindows.requestOpen()
    }
}
