// BandSplit · Created by Omer Aviad
// © 2026 Omer Aviad. All rights reserved.

import BandSplitDSP
import SwiftUI

/// Ten gold faders with presets. Drag a fader; double-click resets it.
struct EQPanel: View {
    @Binding var gains: EQGains
    var faderHeight: CGFloat = 104
    var backdrop: AnyView? = nil     // e.g. the live spectrum, drawn behind the faders

    var body: some View {
        VStack(spacing: 8) {
            ZStack(alignment: .top) {
                if let backdrop { backdrop.frame(height: faderHeight).padding(.top, 15).padding(.horizontal, 6).allowsHitTesting(false) }
            HStack(alignment: .bottom, spacing: 0) {
                ForEach(0..<EQGains.count, id: \.self) { i in
                    EQFader(value: Binding(get: { gains[i] }, set: { gains[i] = $0 }),
                            label: EQGains.labels[i], height: faderHeight)
                        .frame(maxWidth: .infinity)
                }
            }
            }
            HStack(spacing: 6) {
                ForEach(EQGains.presets, id: \.0) { preset in
                    Button(preset.0) { gains = preset.1 }
                        .buttonStyle(PresetButtonStyle(selected: gains == preset.1))
                }
                Spacer(minLength: 0)
            }
        }
    }
}

struct EQFader: View {
    @Binding var value: Double
    let label: String
    let height: CGFloat
    private let range = 12.0

    var body: some View {
        VStack(spacing: 5) {
            Text(value.rounded() == 0 ? "0" : String(format: "%+.0f", value.rounded()))
                .font(.system(size: 9).monospacedDigit()).foregroundStyle(value.rounded() == 0 ? Lux.faint : Lux.goldLight)
            GeometryReader { geo in
                let h = geo.size.height
                let mid = h / 2
                let y = mid - CGFloat(value / range) * (h / 2 - 7)
                ZStack {
                    Capsule().fill(Color.white.opacity(0.07)).frame(width: 4)
                    Rectangle().fill(Lux.gold.opacity(0.25)).frame(width: 10, height: 1).position(x: geo.size.width / 2, y: mid)
                    Capsule().fill(Lux.goldGradient)
                        .frame(width: 4, height: abs(y - mid))
                        .position(x: geo.size.width / 2, y: (y + mid) / 2)
                        .shadow(color: Lux.gold.opacity(0.6), radius: 3)
                    Circle().fill(Lux.goldGradient)
                        .overlay(Circle().strokeBorder(Color.white.opacity(0.4), lineWidth: 0.5))
                        .frame(width: 13, height: 13)
                        .shadow(color: Lux.gold.opacity(0.7), radius: 4)
                        .position(x: geo.size.width / 2, y: y)
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                    let v = (mid - g.location.y) / (h / 2 - 7) * range
                    value = (min(max(v, -range), range) * 2).rounded() / 2
                })
                .onTapGesture(count: 2) { value = 0 }
            }
            .frame(height: height)
            Text(label).font(.system(size: 8.5, weight: .medium)).foregroundStyle(Lux.muted)
        }
    }
}

struct PresetButtonStyle: ButtonStyle {
    let selected: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(selected ? Color.black.opacity(0.85) : Lux.gold)
            .padding(.horizontal, 9).padding(.vertical, 3)
            .background(Capsule().fill(selected ? AnyShapeStyle(Lux.goldGradient) : AnyShapeStyle(Color.clear)))
            .overlay(Capsule().strokeBorder(Lux.gold.opacity(selected ? 0 : 0.35), lineWidth: 0.8))
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}
