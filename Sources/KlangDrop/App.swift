import AppKit
import SwiftUI

@main
struct KlangDropApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        Window("Klang Drop", id: "main") {
            ContentView()
                .frame(minWidth: 460, minHeight: 560)
                .preferredColorScheme(.dark)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 980, height: 660)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Открыть…") { AppDelegate.openPanel() }.keyboardShortcut("o")
            }
            CommandMenu("Управление") {
                Button("Играть / пауза") { Player.shared.togglePlay() }.keyboardShortcut(.space, modifiers: [])
                Button("Следующий") { Player.shared.next() }.keyboardShortcut(.rightArrow, modifiers: .command)
                Button("Предыдущий") { Player.shared.previous() }.keyboardShortcut(.leftArrow, modifiers: .command)
                Divider()
                Button("Громче") { Player.shared.nudgeVolume(+1) }.keyboardShortcut(.upArrow, modifiers: .command)
                Button("Тише") { Player.shared.nudgeVolume(-1) }.keyboardShortcut(.downArrow, modifiers: .command)
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        Task { @MainActor in Player.shared.start() }
    }

    /// Files dropped on the Dock icon or opened with "Open With → Klang Drop".
    func application(_ application: NSApplication, open urls: [URL]) {
        Task { @MainActor in Player.shared.add(urls) }
    }

    /// The music keeps playing on the speaker with the window closed; the Dock icon brings it back.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    @MainActor
    static func openPanel() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "Играть"
        guard panel.runModal() == .OK else { return }
        Player.shared.add(panel.urls)
    }
}
