// Renders the app icon: swift Icon/render.swift <out.png>
import AppKit
import SwiftUI

let C: CGFloat = 1024, S: CGFloat = 824, R: CGFloat = 185

func hex(_ h: UInt32) -> Color {
    Color(red: Double((h >> 16) & 0xff) / 255, green: Double((h >> 8) & 0xff) / 255, blue: Double(h & 0xff) / 255)
}

/// A file dropping into a speaker cone.
struct Icon: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: R, style: .continuous)
                .fill(LinearGradient(colors: [hex(0x12B886), hex(0x0B7A75), hex(0x0B3D5C)], startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay(RoundedRectangle(cornerRadius: R, style: .continuous)
                    .fill(LinearGradient(colors: [.white.opacity(0.18), .clear], startPoint: .top, endPoint: .center)))
                .overlay {
                    ZStack {
                        ZStack {
                            Circle().fill(.white).frame(width: 400)
                            Circle().fill(LinearGradient(colors: [hex(0x0E6B6B), hex(0x0A3A4F)], startPoint: .top, endPoint: .bottom)).frame(width: 330)
                            Circle().stroke(.white.opacity(0.25), lineWidth: 7).frame(width: 240)
                            Circle().fill(LinearGradient(colors: [.white, hex(0xCFF5E7)], startPoint: .topLeading, endPoint: .bottomTrailing)).frame(width: 116)
                        }
                        .offset(y: 120)
                        Image(systemName: "arrow.down")
                            .font(.system(size: 250, weight: .black))
                            .foregroundStyle(.white)
                            .shadow(color: .black.opacity(0.3), radius: 10, y: 6)
                            .offset(y: -190)
                    }
                    .frame(width: S, height: S)
                    .clipShape(RoundedRectangle(cornerRadius: R, style: .continuous))
                }
                .frame(width: S, height: S)
                .shadow(color: .black.opacity(0.35), radius: 14, y: 10)
        }
        .frame(width: C, height: C)
    }
}

MainActor.assumeIsolated {
    let r = ImageRenderer(content: Icon())
    r.scale = 1
    guard let img = r.cgImage else { fatalError("render") }
    try! NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])!
        .write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
}
