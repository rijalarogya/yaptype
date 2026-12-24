import AppKit
import SwiftUI

struct RootView: View {
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        Group {
            if settings.hasCompletedOnboarding {
                MainShellView()
            } else {
                OnboardingView()
            }
        }
        .background(OpenMainWindowListener())
        .background(WindowTitleFix())
    }
}

struct MenuBarLabel: View {
    let systemImage: String

    var body: some View {
        Image(systemName: systemImage)
            .accessibilityLabel("Yaptype")
            .overlay(OpenMainWindowListener())
    }
}

struct MenuBarView: View {
    @EnvironmentObject private var pipeline: DictationPipeline
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button(pipeline.phase == .recording ? "Stop Dictating" : (pipeline.phase.isBusy && !pipeline.phase.isError ? "Cancel Dictation" : "Start Dictating")) {
            pipeline.toggleRecording(into: .paste)
        }
        .keyboardShortcut("d")

        Button("Open Yaptype") {
            openInterface()
        }
        .keyboardShortcut("o")

        Button("Note Taker") {
            AppNavigation.shared.go(.noteTaker)
            openInterface()
        }

        Button("Transcribe a file…") {
            AppNavigation.shared.chooseFile()
            openInterface()
        }

        Divider()

        Text(pipeline.statusMessage)

        if AppInstaller.isRunningFromInstaller {
            Text("Open Yaptype from Applications, not the disk image.")
        } else if case .error(let message) = pipeline.phase {
            Text(message)
        }

        Divider()

        Button("Settings…") {
            AppNavigation.shared.go(.general)
            openInterface()
        }
        .keyboardShortcut(",")

        Divider()

        Button("Quit Yaptype") {
            NSApp.terminate(nil)
        }
        .keyboardShortcut("q")
    }

    private func openInterface() {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        if YaptypeWindows.bringMainToFront() { return }
        openWindow(id: YaptypeWindows.id)
        DispatchQueue.main.async {
            YaptypeWindows.bringMainToFront()
        }
    }
}

private struct WindowTitleFix: View {
    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
            .onAppear {
                DispatchQueue.main.async {
                    YaptypeWindows.tagMainWindow(
                        NSApp.windows.first(where: YaptypeWindows.isMainInterface)
                    )
                }
            }
    }
}
