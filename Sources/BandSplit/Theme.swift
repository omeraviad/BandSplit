// BandSplit · Created by Omer Aviad
// © 2026 Omer Aviad. All rights reserved.

import SwiftUI

/// One spacing system for the whole window.
enum GridSize {
    static let gap: CGFloat = 16          // between every card
    static let margin: CGFloat = 24       // window edge
    static let radius: CGFloat = 16       // every card
    static let pad: CGFloat = 16          // inside every card
    static let window: CGFloat = 1180
    static let left: CGFloat = 470        // Room / Now Playing column
    static let topRow: CGFloat = 520      // Room  =  Auto + Speakers + Spatial|Sound
    static let auto: CGFloat = 64
    static let controls: CGFloat = 168    // Spatial | Sound
    static let bottomRow: CGFloat = 212   // Now Playing  =  Master EQ
}

/// Black-and-gold studio look.
enum Lux {
    static let gold = Color(red: 0.86, green: 0.71, blue: 0.42)
    static let goldLight = Color(red: 0.99, green: 0.89, blue: 0.64)
    static let goldDeep = Color(red: 0.62, green: 0.47, blue: 0.22)
    static let goldGradient = LinearGradient(colors: [goldLight, gold, goldDeep], startPoint: .topLeading, endPoint: .bottomTrailing)
    static let barGradient = LinearGradient(colors: [goldDeep, gold, goldLight], startPoint: .bottom, endPoint: .top)
    static let bgTop = Color(red: 0.075, green: 0.072, blue: 0.08)
    static let bgBottom = Color(red: 0.018, green: 0.018, blue: 0.022)
    static let card = Color(red: 0.105, green: 0.102, blue: 0.112)
    static let cardHighlight = Color(red: 0.135, green: 0.13, blue: 0.14)
    static let hairline = gold.opacity(0.16)
    static let text = Color(white: 0.93)
    static let muted = Color(white: 0.56)
    static let faint = Color(white: 0.32)
}

struct LuxBackground: View {
    var body: some View {
        ZStack {
            LinearGradient(colors: [Lux.bgTop, Lux.bgBottom], startPoint: .top, endPoint: .bottom)
            RadialGradient(colors: [Lux.gold.opacity(0.10), .clear], center: .topLeading, startRadius: 10, endRadius: 520)
            RadialGradient(colors: [Lux.gold.opacity(0.05), .clear], center: .bottomTrailing, startRadius: 10, endRadius: 600)
        }
        .ignoresSafeArea()
    }
}

struct LuxCard<Content: View>: View {
    var title: String?
    var trailing: AnyView? = nil
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let title {
                HStack(alignment: .center) {
                    Text(title.uppercased())
                        .font(.system(size: 10.5, weight: .semibold)).tracking(2.6)
                        .foregroundStyle(Lux.gold)
                    Spacer()
                    if let trailing { trailing }
                }
            }
            content
        }
        .padding(GridSize.pad)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)   // fill the grid cell
        .background(
            RoundedRectangle(cornerRadius: GridSize.radius, style: .continuous)
                .fill(LinearGradient(colors: [Lux.cardHighlight, Lux.card], startPoint: .top, endPoint: .bottom))
        )
        .overlay(RoundedRectangle(cornerRadius: GridSize.radius, style: .continuous).strokeBorder(Lux.hairline, lineWidth: 1))
        .shadow(color: .black.opacity(0.45), radius: 18, y: 8)
    }
}

struct GoldButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold)).tracking(0.6)
            .foregroundStyle(Color.black.opacity(0.85))
            .padding(.horizontal, 20).padding(.vertical, 10)
            .background(Capsule().fill(Lux.goldGradient))
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.35), lineWidth: 0.6))
            .shadow(color: Lux.gold.opacity(configuration.isPressed ? 0.2 : 0.45), radius: configuration.isPressed ? 4 : 12)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

struct OutlineButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .medium)).tracking(0.6)
            .foregroundStyle(Lux.goldLight)
            .padding(.horizontal, 18).padding(.vertical, 10)
            .background(Capsule().fill(Color.white.opacity(configuration.isPressed ? 0.08 : 0.03)))
            .overlay(Capsule().strokeBorder(Lux.gold.opacity(0.55), lineWidth: 1))
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
    }
}

struct SmallTextButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(Lux.gold.opacity(configuration.isPressed ? 0.6 : 1))
            .padding(.horizontal, 10).padding(.vertical, 4)
            .overlay(Capsule().strokeBorder(Lux.gold.opacity(0.35), lineWidth: 0.8))
    }
}

/// Thin glowing gold level bar.
struct GlowMeter: View {
    let level: Float
    var height: CGFloat = 4

    var body: some View {
        GeometryReader { geo in
            let db = 20 * log10(max(Double(level), 1e-6))
            let fraction = min(max((db + 54) / 54, 0), 1)
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.06))
                Capsule().fill(db > -1 ? AnyShapeStyle(Color.red) : AnyShapeStyle(Lux.goldGradient))
                    .frame(width: max(geo.size.width * fraction, fraction > 0 ? height : 0))
                    .shadow(color: Lux.gold.opacity(0.7), radius: 4)
            }
        }
        .frame(height: height)
    }
}

/// Uppercase micro label.
struct MicroLabel: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text.uppercased()).font(.system(size: 9.5, weight: .semibold)).tracking(1.8).foregroundStyle(Lux.muted)
    }
}
