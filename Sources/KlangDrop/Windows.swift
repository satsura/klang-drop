import AppKit
import SwiftUI

/// The main window, the card it folds into, and the stage.
@MainActor
enum Windows {
    static weak var main: NSWindow?
    static var openMain: (() -> Void)?

    static var cardShown: Bool { Card.shared.visible }

    /// Folds the window into the floating card.
    static func collapse() {
        Card.shared.show(near: main)
        main?.orderOut(nil)
    }

    /// Back from the card to the full window.
    static func expand() {
        Card.shared.hide()
        if let m = main {
            m.makeKeyAndOrderFront(nil)
        } else {
            openMain?()
        }
        NSApp.activate()
    }
}

/// Finds the NSWindow a SwiftUI view lives in.
struct WindowReader: NSViewRepresentable {
    let found: (NSWindow) -> Void
    func makeNSView(context: Context) -> NSView { Probe(found: found) }
    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class Probe: NSView {
        let found: (NSWindow) -> Void
        init(found: @escaping (NSWindow) -> Void) { self.found = found; super.init(frame: .zero) }
        required init?(coder: NSCoder) { fatalError() }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let w = window { found(w) }
        }
    }
}

/// A panel that can become key without a title bar (for the buttons in it).
final class FloatingPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

/// Drags the window a SwiftUI view is in (a window without a title bar).
struct WindowDrag: ViewModifier {
    let window: () -> NSWindow?
    @State private var start: (origin: NSPoint, mouse: NSPoint)?

    func body(content: Content) -> some View {
        content.gesture(DragGesture(minimumDistance: 2)
            .onChanged { _ in
                guard let w = window() else { return }
                let m = NSEvent.mouseLocation
                if start == nil { start = (w.frame.origin, m) }
                if let s = start { w.setFrameOrigin(NSPoint(x: s.origin.x + m.x - s.mouse.x, y: s.origin.y + m.y - s.mouse.y)) }
            }
            .onEnded { _ in
                start = nil
                if let w = window() { UserDefaults.standard.set(NSStringFromPoint(w.frame.origin), forKey: "cardOrigin") }
            })
    }
}
