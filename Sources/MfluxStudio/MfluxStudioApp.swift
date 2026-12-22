import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    var onTerminate: (() -> Void)?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationWillTerminate(_ notification: Notification) { onTerminate?() }
}

@main
struct MfluxStudioApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var state = AppState()

    var body: some Scene {
        Window("Mflux Studio", id: "main") {
            ContentView()
                .environment(state)
                .frame(minWidth: 1000, minHeight: 640)
                .onAppear {
                    delegate.onTerminate = { [state] in
                        MainActor.assumeIsolated {
                            state.saveState()
                            state.terminateAllForQuit()
                        }
                    }
                }
        }
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandMenu("Generate") {
                Button("Generate") { state.generate() }
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(!state.validationIssues.isEmpty)
                Button("Stop") { state.stop() }
                    .keyboardShortcut(".", modifiers: .command)
                    .disabled(state.currentJob == nil)
                Button("Cancel All") { state.cancelAll() }
                    .disabled(state.jobs.isEmpty)
                Divider()
                Button(state.showLog ? "Hide Log" : "Show Log") { state.showLog.toggle() }
                    .keyboardShortcut("l", modifiers: .command)
                Button("Copy Command Line") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(state.commandPreview, forType: .string)
                }
                .keyboardShortcut("c", modifiers: [.command, .shift])
                Divider()
                Button("Reload mflux Capabilities") { state.loadCapabilities(refresh: true) }
            }
        }

        Settings {
            SettingsView()
                .environment(state)
        }
    }
}
