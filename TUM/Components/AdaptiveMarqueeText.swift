import SwiftUI
import UIKit

/// Affiche du texte sur une ligne ; défile en marquee uniquement si le contenu dépasse la largeur disponible.
/// Le défilement est porté par Core Animation (pas `TimelineView`) pour rester fluide quand l’écran
/// parent se met à jour souvent (timeline Cityway, carte, véhicules).
struct AdaptiveMarqueeText: View {
    enum Mode: Equatable {
        /// Boucle continue (deux copies du texte).
        case loop
        /// Défile jusqu’à la fin, pause, puis repart du début.
        case restart
        /// Aller-retour infini (sens inverse au lieu de revenir au début).
        case bounce
    }

    let text: String
    var textStyle: UIFont.TextStyle = .subheadline
    var fontWeight: UIFont.Weight = .regular
    var foregroundStyle: Color = .primary
    var lineHeight: CGFloat = 20
    var edgeFadeWidth: CGFloat = 10
    var separator: String = "  •  "
    var scrollSpeed: CGFloat = 30
    var mode: Mode = .loop
    var startPause: TimeInterval = 1.2
    var endPause: TimeInterval = 1.0
    var alignment: Alignment = .leading
    /// Désactiver pour démarrer chaque nouveau texte au début plutôt qu'à une phase partagée.
    var synchronizesPhase: Bool = true

    private var uiFont: UIFont {
        let base = UIFont.preferredFont(forTextStyle: textStyle)
        guard fontWeight != .regular else { return base }
        let descriptor = base.fontDescriptor.addingAttributes([
            .traits: [UIFontDescriptor.TraitKey.weight: fontWeight]
        ])
        return UIFont(descriptor: descriptor, size: base.pointSize)
    }

    var body: some View {
        AdaptiveMarqueeUIView(
            text: text,
            font: uiFont,
            textColor: UIColor(foregroundStyle),
            separatorColor: UIColor(foregroundStyle.opacity(0.45)),
            lineHeight: lineHeight,
            edgeFadeWidth: edgeFadeWidth,
            separator: separator,
            scrollSpeed: scrollSpeed,
            mode: mode,
            startPause: startPause,
            endPause: endPause,
            textAlignment: nsAlignment,
            synchronizesPhase: synchronizesPhase
        )
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: lineHeight, maxHeight: lineHeight, alignment: alignment)
        .accessibilityElement()
        .accessibilityLabel(text)
        .transaction { $0.animation = nil }
    }

    private var nsAlignment: NSTextAlignment {
        if alignment == .center || alignment == .top || alignment == .bottom { return .center }
        if alignment == .trailing || alignment == .topTrailing || alignment == .bottomTrailing { return .right }
        return .left
    }
}

extension AdaptiveMarqueeText: Equatable {
    static func == (lhs: AdaptiveMarqueeText, rhs: AdaptiveMarqueeText) -> Bool {
        lhs.text == rhs.text
            && lhs.textStyle == rhs.textStyle
            && lhs.fontWeight == rhs.fontWeight
            && lhs.lineHeight == rhs.lineHeight
            && lhs.edgeFadeWidth == rhs.edgeFadeWidth
            && lhs.separator == rhs.separator
            && lhs.scrollSpeed == rhs.scrollSpeed
            && lhs.mode == rhs.mode
            && lhs.startPause == rhs.startPause
            && lhs.endPause == rhs.endPause
            && lhs.synchronizesPhase == rhs.synchronizesPhase
    }
}

// MARK: - UIKit / Core Animation

private struct AdaptiveMarqueeUIView: UIViewRepresentable {
    var text: String
    var font: UIFont
    var textColor: UIColor
    var separatorColor: UIColor
    var lineHeight: CGFloat
    var edgeFadeWidth: CGFloat
    var separator: String
    var scrollSpeed: CGFloat
    var mode: AdaptiveMarqueeText.Mode
    var startPause: TimeInterval
    var endPause: TimeInterval
    var textAlignment: NSTextAlignment
    var synchronizesPhase: Bool

    func makeUIView(context: Context) -> AdaptiveMarqueeEngineView {
        let view = AdaptiveMarqueeEngineView()
        view.isUserInteractionEnabled = false
        view.setContentHuggingPriority(.defaultLow, for: .horizontal)
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.setContentHuggingPriority(.required, for: .vertical)
        view.setContentCompressionResistancePriority(.required, for: .vertical)
        return view
    }

    func updateUIView(_ view: AdaptiveMarqueeEngineView, context: Context) {
        view.apply(
            text: text,
            font: font,
            textColor: textColor,
            separatorColor: separatorColor,
            lineHeight: lineHeight,
            edgeFadeWidth: edgeFadeWidth,
            separator: separator,
            scrollSpeed: scrollSpeed,
            mode: mode,
            startPause: startPause,
            endPause: endPause,
            textAlignment: textAlignment,
            synchronizesPhase: synchronizesPhase
        )
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: AdaptiveMarqueeEngineView, context: Context) -> CGSize {
        let fallback = uiView.bounds.width > 1 ? uiView.bounds.width : 10
        let width = proposal.width ?? fallback
        return CGSize(width: width, height: lineHeight)
    }
}

private final class AdaptiveMarqueeEngineView: UIView {
    private let clip = UIView()
    private let mover = UIView()
    private let labelA = UILabel()
    private let labelB = UILabel()
    private let fadeMask = CAGradientLayer()

    private var text = ""
    private var font = UIFont.preferredFont(forTextStyle: .subheadline)
    private var textColor = UIColor.label
    private var separatorColor = UIColor.label.withAlphaComponent(0.45)
    private var lineHeight: CGFloat = 20
    private var edgeFadeWidth: CGFloat = 10
    private var separator = "  •  "
    private var scrollSpeed: CGFloat = 30
    private var mode: AdaptiveMarqueeText.Mode = .loop
    private var startPause: TimeInterval = 1.2
    private var endPause: TimeInterval = 1.0
    private var textAlignment: NSTextAlignment = .left
    private var synchronizesPhase = true

    private var laidOutMotion: MotionSignature?
    private var laidOutScrolling = false

    private static let translationKey = "marquee.translation"
    private static let fadeKey = "marquee.fade"

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: lineHeight)
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isAccessibilityElement = true
        accessibilityTraits = .staticText
        isOpaque = false
        backgroundColor = .clear
        clipsToBounds = true
        clip.isOpaque = false
        clip.backgroundColor = .clear
        mover.isOpaque = false
        mover.backgroundColor = .clear
        clip.clipsToBounds = true
        clip.isUserInteractionEnabled = false
        mover.isUserInteractionEnabled = false

        addSubview(clip)
        clip.addSubview(mover)
        mover.addSubview(labelA)
        mover.addSubview(labelB)

        for label in [labelA, labelB] {
            label.numberOfLines = 1
            label.lineBreakMode = .byClipping
            label.isAccessibilityElement = false
            label.adjustsFontForContentSizeCategory = false
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }

        fadeMask.startPoint = CGPoint(x: 0, y: 0.5)
        fadeMask.endPoint = CGPoint(x: 1, y: 0.5)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        CGSize(
            width: size.width.isFinite && size.width > 0 ? size.width : 1,
            height: lineHeight
        )
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        clip.frame = bounds
        fadeMask.frame = bounds
        rebuildIfNeeded()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            mover.layer.removeAnimation(forKey: Self.translationKey)
            fadeMask.removeAnimation(forKey: Self.fadeKey)
            laidOutMotion = nil
        } else {
            setNeedsLayout()
        }
    }

    func apply(
        text: String,
        font: UIFont,
        textColor: UIColor,
        separatorColor: UIColor,
        lineHeight: CGFloat,
        edgeFadeWidth: CGFloat,
        separator: String,
        scrollSpeed: CGFloat,
        mode: AdaptiveMarqueeText.Mode,
        startPause: TimeInterval,
        endPause: TimeInterval,
        textAlignment: NSTextAlignment,
        synchronizesPhase: Bool
    ) {
        let motionChanged =
            self.text != text
            || self.font != font
            || self.lineHeight != lineHeight
            || self.edgeFadeWidth != edgeFadeWidth
            || self.separator != separator
            || self.scrollSpeed != scrollSpeed
            || self.mode != mode
            || self.startPause != startPause
            || self.endPause != endPause
            || self.textAlignment != textAlignment
            || self.synchronizesPhase != synchronizesPhase
        let colorChanged = resolvedCGColor(self.textColor) != resolvedCGColor(textColor)
            || resolvedCGColor(self.separatorColor) != resolvedCGColor(separatorColor)

        self.text = text
        self.font = font
        self.textColor = textColor
        self.separatorColor = separatorColor
        self.lineHeight = lineHeight
        self.edgeFadeWidth = edgeFadeWidth
        self.separator = separator
        self.scrollSpeed = scrollSpeed
        self.mode = mode
        self.startPause = startPause
        self.endPause = endPause
        self.textAlignment = textAlignment
        self.synchronizesPhase = synchronizesPhase
        accessibilityLabel = text

        if motionChanged {
            laidOutMotion = nil
            invalidateIntrinsicContentSize()
            setNeedsLayout()
        } else if colorChanged {
            applyLabelContent(includeSeparator: mode == .loop && laidOutScrolling)
        }
    }

    private func rebuildIfNeeded() {
        let width = bounds.width
        guard width > 1, bounds.height > 0 else { return }

        let signature = MotionSignature(
            text: text,
            separator: separator,
            fontName: font.fontName,
            fontSize: font.pointSize,
            mode: mode,
            scrollSpeed: scrollSpeed,
            startPause: startPause,
            endPause: endPause,
            synchronizesPhase: synchronizesPhase,
            edgeFadeWidth: edgeFadeWidth,
            alignment: textAlignment.rawValue,
            width: (width * 2).rounded() / 2,
            height: (bounds.height * 2).rounded() / 2
        )

        if laidOutMotion == signature {
            fadeMask.frame = bounds
            let animationMissing = laidOutScrolling
                && window != nil
                && mover.layer.animation(forKey: Self.translationKey) == nil
            if animationMissing {
                rebuild()
            }
            return
        }

        laidOutMotion = signature
        rebuild()
    }

    private func rebuild() {
        let segmentWidth: CGFloat
        let overflow: CGFloat
        let scrolling: Bool

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        mover.layer.removeAnimation(forKey: Self.translationKey)
        fadeMask.removeAnimation(forKey: Self.fadeKey)
        mover.layer.transform = CATransform3DIdentity
        // Mesurer le texte seul : le « • » n’est qu’un séparateur entre deux copies en boucle.
        applyLabelContent(includeSeparator: false)
        let textWidth = measuredSegmentWidth()
        overflow = max(0, textWidth - bounds.width)
        scrolling = overflow > 2 && scrollSpeed > 0
        let looping = scrolling && mode == .loop
        if looping {
            applyLabelContent(includeSeparator: true)
        }
        segmentWidth = measuredSegmentWidth()
        labelB.isHidden = !looping
        positionLabels(segmentWidth: segmentWidth, scrolling: scrolling)
        applyFadeMask(scrolling: scrolling)
        CATransaction.commit()

        laidOutScrolling = scrolling
        guard scrolling else { return }
        addScrollAnimation(segmentWidth: segmentWidth, overflow: overflow)
    }

    private func resolvedCGColor(_ color: UIColor) -> CGColor {
        color.resolvedColor(with: traitCollection).cgColor
    }

    private func applyLabelContent(includeSeparator: Bool) {
        let attributed = makeSegment(includeSeparator: includeSeparator)
        labelA.attributedText = attributed
        labelB.attributedText = attributed
        labelA.font = font
        labelB.font = font
    }

    private func makeSegment(includeSeparator: Bool) -> NSAttributedString {
        let result = NSMutableAttributedString()
        result.append(NSAttributedString(string: text, attributes: [
            .font: font,
            .foregroundColor: textColor
        ]))
        if includeSeparator {
            result.append(NSAttributedString(string: separator, attributes: [
                .font: font,
                .foregroundColor: separatorColor
            ]))
        }
        return result
    }

    private func measuredSegmentWidth() -> CGFloat {
        let size = labelA.sizeThatFits(CGSize(width: CGFloat.greatestFiniteMagnitude, height: bounds.height))
        return max(size.width, 0)
    }

    private func positionLabels(segmentWidth: CGFloat, scrolling: Bool) {
        let fitted = labelA.sizeThatFits(CGSize(width: CGFloat.greatestFiniteMagnitude, height: bounds.height))
        let labelH = min(max(fitted.height, font.lineHeight), bounds.height)
        let y = ((bounds.height - labelH) / 2).rounded(.toNearestOrAwayFromZero)
        var x: CGFloat = 0
        if !scrolling {
            switch textAlignment {
            case .center:
                x = max(0, (bounds.width - segmentWidth) / 2)
            case .right:
                x = max(0, bounds.width - segmentWidth)
            default:
                x = 0
            }
        }

        labelA.frame = CGRect(x: x, y: y, width: segmentWidth, height: labelH)
        if scrolling && mode == .loop {
            labelB.frame = CGRect(x: x + segmentWidth, y: y, width: segmentWidth, height: labelH)
            mover.frame = CGRect(x: 0, y: 0, width: segmentWidth * 2 + x, height: bounds.height)
        } else {
            labelB.frame = .zero
            mover.frame = CGRect(x: 0, y: 0, width: max(segmentWidth + x, bounds.width), height: bounds.height)
        }
    }

    private func applyFadeMask(scrolling: Bool) {
        guard scrolling, edgeFadeWidth > 0, bounds.width > 1 else {
            clip.layer.mask = nil
            return
        }
        fadeMask.frame = bounds
        fadeMask.locations = fadeLocations()
        fadeMask.colors = fadeColors(leading: mode == .loop, trailing: true)
        clip.layer.mask = fadeMask
    }

    private func fadeLocations() -> [NSNumber] {
        let w = max(bounds.width, 1)
        let fade = min(edgeFadeWidth, w * 0.22)
        let inset = Double(fade / w)
        return [0, inset, 1 - inset, 1].map { NSNumber(value: $0) }
    }

    private func fadeColors(leading: Bool, trailing: Bool) -> [CGColor] {
        let clear = UIColor.clear.cgColor
        let opaque = UIColor.black.cgColor
        return [
            leading ? clear : opaque,
            opaque,
            opaque,
            trailing ? clear : opaque
        ]
    }

    private func addScrollAnimation(segmentWidth: CGFloat, overflow: CGFloat) {
        let translation = makeTranslationAnimation()

        switch mode {
        case .loop:
            let duration = TimeInterval(segmentWidth / scrollSpeed)
            guard duration > 0.01 else { return }
            translation.values = [0, -segmentWidth]
            translation.keyTimes = [0, 1]
            translation.timingFunctions = [CAMediaTimingFunction(name: .linear)]
            translation.duration = duration
            translation.timeOffset = phase(in: duration)
            mover.layer.add(translation, forKey: Self.translationKey)

        case .restart:
            let scrollDuration = TimeInterval(overflow / scrollSpeed)
            let snap = 1.0 / 60.0
            let cycle = startPause + scrollDuration + endPause + snap
            guard cycle > 0.01 else { return }
            let t1 = startPause / cycle
            let t2 = (startPause + scrollDuration) / cycle
            let t3 = (startPause + scrollDuration + endPause) / cycle
            translation.values = [0, 0, -overflow, -overflow, 0]
            translation.keyTimes = [0, t1, t2, t3, 1].map { NSNumber(value: $0) }
            translation.timingFunctions = Array(
                repeating: CAMediaTimingFunction(name: .linear),
                count: 4
            )
            translation.duration = cycle
            translation.timeOffset = phase(in: cycle)
            mover.layer.add(translation, forKey: Self.translationKey)
            addFadeAnimation(
                cycle: cycle,
                timeOffset: translation.timeOffset,
                keyTimes: [0, t1, t2, t3, 1],
                colors: [
                    fadeColors(leading: false, trailing: true),
                    fadeColors(leading: true, trailing: true),
                    fadeColors(leading: true, trailing: false),
                    fadeColors(leading: false, trailing: true),
                    fadeColors(leading: false, trailing: true)
                ]
            )

        case .bounce:
            let scrollDuration = TimeInterval(overflow / scrollSpeed)
            let cycle = startPause + scrollDuration + endPause + scrollDuration
            guard cycle > 0.01 else { return }
            let t1 = startPause / cycle
            let t2 = (startPause + scrollDuration) / cycle
            let t3 = (startPause + scrollDuration + endPause) / cycle
            translation.values = [0, 0, -overflow, -overflow, 0]
            translation.keyTimes = [0, t1, t2, t3, 1].map { NSNumber(value: $0) }
            translation.timingFunctions = Array(
                repeating: CAMediaTimingFunction(name: .linear),
                count: 4
            )
            translation.duration = cycle
            translation.timeOffset = phase(in: cycle)
            mover.layer.add(translation, forKey: Self.translationKey)
            addFadeAnimation(
                cycle: cycle,
                timeOffset: translation.timeOffset,
                keyTimes: [0, t1, t2, t3, 1],
                colors: [
                    fadeColors(leading: false, trailing: true),
                    fadeColors(leading: true, trailing: true),
                    fadeColors(leading: true, trailing: false),
                    fadeColors(leading: true, trailing: true),
                    fadeColors(leading: false, trailing: true)
                ]
            )
        }
    }

    private func makeTranslationAnimation() -> CAKeyframeAnimation {
        let translation = CAKeyframeAnimation(keyPath: "transform.translation.x")
        translation.repeatCount = .infinity
        translation.fillMode = .both
        translation.isRemovedOnCompletion = false
        translation.calculationMode = .linear
        translation.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 120, preferred: 60)
        return translation
    }

    private func phase(in cycle: TimeInterval) -> CFTimeInterval {
        guard synchronizesPhase else { return 0 }
        return Date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: max(cycle, 0.001))
    }

    private func addFadeAnimation(
        cycle: TimeInterval,
        timeOffset: CFTimeInterval,
        keyTimes: [Double],
        colors: [[CGColor]]
    ) {
        guard edgeFadeWidth > 0 else { return }
        let anim = CAKeyframeAnimation(keyPath: "colors")
        anim.values = colors
        anim.keyTimes = keyTimes.map { NSNumber(value: $0) }
        anim.duration = cycle
        anim.timeOffset = timeOffset
        anim.repeatCount = .infinity
        anim.fillMode = .both
        anim.isRemovedOnCompletion = false
        anim.calculationMode = .discrete
        anim.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 120, preferred: 60)
        fadeMask.add(anim, forKey: Self.fadeKey)
    }
}

private struct MotionSignature: Equatable {
    var text: String
    var separator: String
    var fontName: String
    var fontSize: CGFloat
    var mode: AdaptiveMarqueeText.Mode
    var scrollSpeed: CGFloat
    var startPause: TimeInterval
    var endPause: TimeInterval
    var synchronizesPhase: Bool
    var edgeFadeWidth: CGFloat
    var alignment: Int
    var width: CGFloat
    var height: CGFloat
}
