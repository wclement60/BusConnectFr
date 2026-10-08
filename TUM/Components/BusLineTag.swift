import SwiftUI

struct BusLineTag: View {
    let route: BusRoute
    var size: CGFloat = 14
    /// Aligné BusConnect-RN : header/Direction 72, liste 44, petit 40.
    var minWidth: CGFloat? = nil

    private var resolvedMinWidth: CGFloat {
        if let minWidth { return minWidth }
        if size >= 16 { return 72 }
        if size >= 14 { return 44 }
        return 40
    }

    private var badgeHeight: CGFloat {
        if size >= 16 { return 32 }
        if size >= 14 { return 26 }
        return 22
    }

    var body: some View {
        RouteBadgeContent(
            text: IDFMTransportSource.matches(route.networkId)
                ? IDFMTransportSource.badgeLabel(for: route) : route.displayName,
            textColor: UIColor(route.badgeTextColor),
            mode: IDFMTransportSource.badgeMode(for: route),
            iconSize: size >= 16 ? 15 : 12
        )
        .frame(width: resolvedMinWidth, height: badgeHeight)
        .background(route.badgeColor, in: Rectangle())
    }
}

/// Le pictogramme IDFM accompagne le numéro ; les autres réseaux gardent leur badge.
struct RouteBadgeContent: View {
    let text: String
    let textColor: UIColor
    var mode: String? = nil
    var iconSize: CGFloat = 13
    var inset: CGFloat = 1.5

    var body: some View {
        Group {
            if let symbol = IDFMTransportSource.badgeSymbol(forMode: mode) {
                HStack(spacing: 2) {
                    Image(systemName: symbol)
                        .font(.system(size: iconSize, weight: .semibold))
                        .foregroundStyle(Color(textColor))
                        .frame(width: iconSize + 1)
                        .accessibilityHidden(true)
                    FillingRouteBadgeText(text: text, textColor: textColor, inset: inset)
                }
                .padding(.leading, inset + 1)
                .padding(.trailing, inset)
            } else {
                FillingRouteBadgeText(text: text, textColor: textColor, inset: inset)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([mode, text].compactMap { $0 }.joined(separator: " "))
    }
}

/// Police la plus grande qui tient dans le badge (1,5 pt de marge).
struct FillingRouteBadgeText: UIViewRepresentable {
    let text: String
    let textColor: UIColor
    var inset: CGFloat = 1.5
    var fontWeight: UIFont.Weight = .bold

    func makeUIView(context: Context) -> FillingRouteBadgeLabel {
        let label = FillingRouteBadgeLabel()
        label.inset = inset
        label.fontWeight = fontWeight
        label.textAlignment = .center
        label.numberOfLines = 1
        label.lineBreakMode = .byClipping
        label.baselineAdjustment = .alignCenters
        label.adjustsFontForContentSizeCategory = false
        label.setContentHuggingPriority(.defaultLow, for: .horizontal)
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.setContentHuggingPriority(.defaultLow, for: .vertical)
        label.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        return label
    }

    func updateUIView(_ label: FillingRouteBadgeLabel, context: Context) {
        label.inset = inset
        label.fontWeight = fontWeight
        label.text = text
        label.textColor = textColor
        label.setNeedsLayout()
        label.fitFontToBounds()
    }
}

final class FillingRouteBadgeLabel: UILabel {
    var inset: CGFloat = 1.5
    var fontWeight: UIFont.Weight = .bold

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: UIView.noIntrinsicMetric)
    }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        CGSize(
            width: size.width.isFinite && size.width > 0 ? size.width : 1,
            height: size.height.isFinite && size.height > 0 ? size.height : 1
        )
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        fitFontToBounds()
    }

    func fitFontToBounds() {
        guard let text, !text.isEmpty else { return }
        let maxW = max(1, bounds.width - inset * 2)
        let maxH = max(1, bounds.height - inset * 2)
        var lo: CGFloat = 5
        var hi = max(maxH * 1.25, 8)
        for _ in 0..<16 {
            let mid = (lo + hi) / 2
            let font = Self.rounded(mid, weight: fontWeight)
            let size = (text as NSString).boundingRect(
                with: CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: [.font: font],
                context: nil
            ).integral
            if size.width <= maxW, size.height <= maxH {
                lo = mid
            } else {
                hi = mid
            }
        }
        font = Self.rounded((lo * 10).rounded() / 10, weight: fontWeight)
    }

    private static func rounded(_ size: CGFloat, weight: UIFont.Weight) -> UIFont {
        let base = UIFont.systemFont(ofSize: size, weight: weight)
        guard let descriptor = base.fontDescriptor.withDesign(.rounded) else { return base }
        return UIFont(descriptor: descriptor, size: size)
    }
}

struct LoadingView: View {
    var body: some View {
        VStack(spacing: 16) {
            ProgressView()
                .controlSize(.large)
            Text("Chargement...")
                .foregroundStyle(.secondary)
                .font(.subheadline)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct ErrorView: View {
    let message: String
    let retry: () -> Void

    var body: some View {
        VStack(spacing: 20) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 48))
                .foregroundStyle(.orange)
            Text(message)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            Button("Réessayer", action: retry)
                .buttonStyle(.borderedProminent)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct EmptyStateView: View {
    let icon: String
    let title: String
    let subtitle: String

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: icon)
                .font(.system(size: 52))
                .foregroundStyle(.tertiary)
            Text(title)
                .font(.headline)
            Text(subtitle)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
