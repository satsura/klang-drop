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
                Button("Очистить очередь") { Player.shared.clear() }.keyboardShortcut(.delete, modifiers: .command)
                Divider()
                Button("Случайный порядок") { Player.shared.toggleShuffle() }.keyboardShortcut("s", modifiers: [.command, .shift])
                Button("Текст песни") {
                    let d = UserDefaults.standard
                    d.set(d.string(forKey: "pane") == "lyrics" ? "queue" : "lyrics", forKey: "pane")
                }.keyboardShortcut("l")
                Divider()
                Button("Свернуть в карточку") { Windows.cardShown ? Windows.expand() : Windows.collapse() }
                    .keyboardShortcut("m", modifiers: [.command, .shift])
                Button("Сцена на весь экран") { Stage.shared.toggle() }.keyboardShortcut("f", modifiers: [.command, .shift])
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        Task { @MainActor in
            Player.shared.start()
            NowPlaying.shared.start()
            // Debug: open the card or the stage at launch (screenshots).
            let args = ProcessInfo.processInfo.arguments
            if args.contains("--card") { DispatchQueue.main.asyncAfter(deadline: .now() + 6) { Windows.collapse() } }
            if args.contains("--stage") { DispatchQueue.main.asyncAfter(deadline: .now() + 6) { Stage.shared.show() } }
        }
    }

    /// The Dock icon unfolds the card back into the window.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if Windows.cardShown || Windows.main?.isVisible == false {
            MainActor.assumeIsolated { Windows.expand() }
            return false
        }
        return true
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
