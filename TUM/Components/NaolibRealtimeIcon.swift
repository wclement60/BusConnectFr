import SwiftUI

/// Icône temps réel Naolib (plan.naolib.fr/img/icon_rt.svg) — deux arcs animés en coin.
struct NaolibRealtimeIcon: View {
    let tint: Color
    var animated: Bool = true
    var lineWidth: CGFloat = 3.2

    var body: some View {
        if animated {
            TimelineView(.animation(minimumInterval: 1.0 / 24.0)) { timeline in
                let phase = timeline.date.timeIntervalSinceReferenceDate
                    .truncatingRemainder(dividingBy: 1.25) / 1.25
                iconContent(outerOpacity: Self.opacity(for: .outer, phase: phase),
                            innerOpacity: Self.opacity(for: .inner, phase: phase))
            }
        } else {
            iconContent(outerOpacity: 1, innerOpacity: 1)
        }
    }

    private func iconContent(outerOpacity: Double, innerOpacity: Double) -> some View {
        ZStack(alignment: .bottomLeading) {
            NaolibRealtimeArc(kind: .outer)
                .stroke(tint, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .opacity(outerOpacity)
            NaolibRealtimeArc(kind: .inner)
                .stroke(tint, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .opacity(innerOpacity)
        }
    }

    private enum ArcWave {
        case outer
        case inner
    }

    private static func opacity(for wave: ArcWave, phase: Double) -> Double {
        switch wave {
        case .outer:
            if phase < 0.5 { return 1 }
            if phase < 0.75 { return 1 - (phase - 0.5) / 0.25 * 0.7 }
            return 0.3 + (phase - 0.75) / 0.25 * 0.7
        case .inner:
            if phase < 0.25 { return 1 }
            if phase < 0.5 { return 1 - (phase - 0.25) / 0.25 * 0.7 }
            if phase < 0.75 { return 0.3 + (phase - 0.5) / 0.25 * 0.7 }
            return 1
        }
    }
}

struct NaolibRealtimeArc: Shape {
    enum Kind {
        case outer
        case inner
    }

    let kind: Kind

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let anchor = CGPoint(x: rect.minX + 1.5, y: rect.maxY - 1.5)
        let maxRadius = min(rect.width, rect.height) * 0.92
        let radius = kind == .outer ? maxRadius : maxRadius * 0.58

        path.addArc(
            center: anchor,
            radius: radius,
            startAngle: .degrees(-90),
            endAngle: .degrees(0),
            clockwise: false
        )
        return path
    }
}

/// Badge temps réel (direct vs théorique) — utilisé sur le plan interactif et les horaires.
struct TransitLiveIndicator: View {
    let isLive: Bool
    let tint: Color

    var body: some View {
        if isLive {
            NaolibRealtimeIcon(tint: tint, animated: true)
                .frame(width: 18, height: 18)
                .accessibilityLabel("Horaire en direct")
        } else {
            Image(systemName: "clock")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(tint.opacity(0.55))
                .accessibilityLabel("Horaire théorique")
        }
    }
}
