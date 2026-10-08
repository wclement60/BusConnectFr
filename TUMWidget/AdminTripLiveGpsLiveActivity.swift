import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit
#if canImport(UIKit)
import UIKit
#endif

struct AdminTripLiveGpsLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: AdminTripLiveGpsAttributes.self) { context in
            lockScreen(context.state)
        } dynamicIsland: { context in
            let state = context.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    lineBadge(state, size: .island)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    busConnectLogo(height: 14)
                }
                DynamicIslandExpandedRegion(.center) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("En direct")
                            .font(.system(size: 10, weight: .bold, design: .rounded))
                            .foregroundStyle(.white.opacity(0.7))
                        Text(minutesCaption(state))
                            .font(.system(size: 13, weight: .heavy, design: .rounded))
                            .foregroundStyle(.white)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 10) {
                        liveTimeline(state, ink: .white, rail: state.badgeColor)
                        disconnectButton(fill: state.badgeColor, ink: state.onBadge)
                    }
                    .padding(.top, 2)
                }
            } compactLeading: {
                lineBadge(state, size: .compact)
            } compactTrailing: {
                compactMinutes(state)
            } minimal: {
                Text(state.compactMinutesLabel)
                    .font(.system(size: 11, weight: .heavy, design: .rounded))
                    .foregroundStyle(state.badgeColor)
                    .minimumScaleFactor(0.6)
            }
        }
    }

    private func lockScreen(_ state: AdminTripLiveGpsAttributes.ContentState) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 10) {
                lineBadge(state, size: .lock)
                VStack(alignment: .leading, spacing: 2) {
                    Text("POSITION INSTANTANÉE")
                        .font(.system(size: 10, weight: .bold, design: .rounded))
                        .tracking(0.8)
                        .foregroundStyle(.black.opacity(0.45))
                    Text(minutesCaption(state))
                        .font(.system(size: 15, weight: .heavy, design: .rounded))
                        .foregroundStyle(.black)
                }
                Spacer(minLength: 8)
                busConnectLogo(height: 18)
            }

            liveTimeline(state, ink: .black, rail: state.badgeColor)

            disconnectButton(fill: state.badgeColor, ink: state.onBadge)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .activityBackgroundTint(.white)
        .activitySystemActionForegroundColor(.black)
    }

    private func liveTimeline(
        _ state: AdminTripLiveGpsAttributes.ContentState,
        ink: Color,
        rail: Color
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            GeometryReader { geo in
                let progress = max(0, min(1, state.progress))
                let x = max(6, min(geo.size.width - 6, geo.size.width * progress))
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(rail.opacity(0.22))
                        .frame(height: 5)
                    Capsule()
                        .fill(rail)
                        .frame(width: x, height: 5)
                    Circle()
                        .fill(rail)
                        .frame(width: 12, height: 12)
                        .overlay {
                            Circle()
                                .fill(.white)
                                .frame(width: 5, height: 5)
                        }
                        .offset(x: x - 6)
                }
                .frame(maxHeight: .infinity, alignment: .center)
            }
            .frame(height: 16)

            HStack(alignment: .firstTextBaseline) {
                Text(state.originName.isEmpty ? "—" : state.originName)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text(state.destinationName.isEmpty ? "—" : state.destinationName)
                    .lineLimit(1)
                    .multilineTextAlignment(.trailing)
            }
            .font(.system(size: 11, weight: .semibold, design: .rounded))
            .foregroundStyle(ink.opacity(0.7))

            if !state.nextStopName.isEmpty {
                Text("Prochain · \(state.nextStopName)")
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .foregroundStyle(ink)
                    .lineLimit(1)
            }
        }
    }

    private func compactMinutes(_ state: AdminTripLiveGpsAttributes.ContentState) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 2) {
            Text(state.compactMinutesLabel)
                .font(.system(size: 16, weight: .heavy, design: .rounded))
                .monospacedDigit()
            if state.minutesToTerminus > 0 {
                Text("min")
                    .font(.system(size: 9, weight: .bold, design: .rounded))
            }
        }
        .foregroundStyle(.white)
        .minimumScaleFactor(0.7)
    }

    private func minutesCaption(_ state: AdminTripLiveGpsAttributes.ContentState) -> String {
        if state.minutesToTerminus <= 0 {
            return "Terminus"
        }
        return "\(state.minutesToTerminus) min · terminus"
    }

    private func busConnectLogo(height: CGFloat) -> some View {
        Group {
            if let image = BusConnectLogoAsset.transparent {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
            } else {
                Image("busconnect-logo")
                    .renderingMode(.original)
                    .resizable()
                    .scaledToFit()
            }
        }
        .frame(height: height)
        .accessibilityLabel("Bus Connect")
    }

    private func disconnectButton(fill: Color, ink: Color) -> some View {
        Button(intent: DisconnectAdminTripLiveGpsIntent()) {
            Text("Se déconnecter")
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 2)
        }
        .buttonStyle(.plain)
        .foregroundStyle(ink)
        .padding(.vertical, 8)
        .background(fill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private enum BadgeSize {
        case lock, island, compact

        var fontSize: CGFloat {
            switch self {
            case .lock: return 17
            case .island: return 14
            case .compact: return 12
            }
        }

        var horizontal: CGFloat {
            switch self {
            case .lock: return 9
            case .island: return 7
            case .compact: return 6
            }
        }

        var vertical: CGFloat {
            switch self {
            case .lock: return 5
            case .island: return 4
            case .compact: return 3
            }
        }
    }

    private func lineBadge(
        _ state: AdminTripLiveGpsAttributes.ContentState,
        size: BadgeSize
    ) -> some View {
        Text(compactLine(state.lineNumber))
            .font(.system(size: size.fontSize, weight: .heavy, design: .rounded))
            .foregroundStyle(state.onBadge)
            .padding(.horizontal, size.horizontal)
            .padding(.vertical, size.vertical)
            .lineLimit(1)
            .minimumScaleFactor(0.55)
            .background(state.badgeColor, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
    }

    private func compactLine(_ line: String) -> String {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "—" : trimmed
    }
}

#if canImport(UIKit)
private enum BusConnectLogoAsset {
    static let transparent: UIImage? = {
        guard let source = UIImage(named: "busconnect-logo") else { return nil }
        return knockingOutBlack(source)
    }()

    private static func knockingOutBlack(_ image: UIImage) -> UIImage? {
        guard let cg = image.cgImage else { return nil }
        let width = cg.width
        let height = cg.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        guard let context = CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
        let threshold: UInt8 = 32
        for i in stride(from: 0, to: pixels.count, by: 4) {
            if pixels[i] <= threshold, pixels[i + 1] <= threshold, pixels[i + 2] <= threshold {
                pixels[i] = 0
                pixels[i + 1] = 0
                pixels[i + 2] = 0
                pixels[i + 3] = 0
            }
        }
        guard let output = context.makeImage() else { return nil }
        return UIImage(cgImage: output, scale: image.scale, orientation: image.imageOrientation)
    }
}
#endif
