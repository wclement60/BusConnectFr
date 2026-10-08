import SwiftUI
import MapKit

struct ItineraryMapView: View {
    let network: BusNetwork
    let result: ItineraryResult
    let origin: ItinerarySearchStop
    let destination: ItinerarySearchStop

    @Environment(\.dismiss) private var dismiss
    @State private var mapPayload: ItineraryMapPayload?
    @State private var showDetails = false
    @State private var mapError: String?
    @State private var mapGeneration = UUID()

    var body: some View {
        ZStack {
            ItineraryRouteMapView(payload: mapPayload)
                .ignoresSafeArea()

            if mapPayload == nil {
                Color(.systemGroupedBackground).opacity(0.55).ignoresSafeArea()
                if let mapError {
                    Text(mapError).font(.callout).multilineTextAlignment(.center)
                        .padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16)).padding(24)
                } else {
                    ProgressView("Préparation de la carte…")
                }
            }

            VStack {
                HStack {
                    Button { dismiss() } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(.primary)
                            .frame(width: 40, height: 40)
                            .background(.regularMaterial, in: Circle())
                    }
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                Spacer()
            }

            VStack {
                Spacer()
                bottomPanel
            }
        }
        .task(id: result.id) {
            let generation = UUID()
            mapGeneration = generation
            mapPayload = nil
            mapError = nil
            do {
                let built = try await ItineraryService.buildMapSegmentsChecked(
                    networkId: network.networkId, result: result, origin: origin, destination: destination
                )
                guard !Task.isCancelled, generation == mapGeneration else { return }
                mapPayload = ItineraryMapPayload(segments: built.0, annotations: built.1)
            } catch {
                guard !Task.isCancelled, generation == mapGeneration else { return }
                mapError = error.localizedDescription
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .gtfsPublishedDataDidChange)) { notification in
            guard result.segments.first?.sourceVersion != nil,
                  notification.object == nil || notification.object as? String == network.networkId else { return }
            mapGeneration = UUID()
            mapPayload = nil
            mapError = "Les horaires ont été mis à jour. Relancez la recherche pour afficher la carte."
        }
    }

    private var bottomPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            Capsule()
                .fill(Color.secondary.opacity(0.35))
                .frame(width: 36, height: 5)
                .frame(maxWidth: .infinity)

            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(ItineraryFormatting.formatTime(result.departureTime)) → \(ItineraryFormatting.formatTime(result.arrivalTime))")
                        .font(.headline.monospacedDigit())
                    Text(ItineraryFormatting.formatDuration(result.duration))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    withAnimation(.spring(response: 0.3)) { showDetails.toggle() }
                } label: {
                    Image(systemName: showDetails ? "chevron.down" : "chevron.up")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 28)
                        .background(Color(.tertiarySystemFill), in: Circle())
                }
            }

            HStack(spacing: 8) {
                legendDot(.green)
                Text(origin.stopName).font(.caption).lineLimit(1)
            }

            if let payload = mapPayload {
                ForEach(payload.annotations.filter { $0.role == .transfer }) { stop in
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "arrow.down.circle.fill")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.orange)
                            .frame(width: 14)
                            .padding(.top, 2)
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                if let alightTime = stop.alightTime {
                                    Text(ItineraryFormatting.formatTime(alightTime))
                                        .font(.caption.weight(.semibold).monospacedDigit())
                                        .foregroundStyle(.primary)
                                }
                                Text("Descendre")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.orange)
                            }
                            Text(stop.name)
                                .font(.caption)
                                .lineLimit(2)
                            if let from = stop.fromRouteName, let to = stop.toRouteName {
                                HStack(spacing: 4) {
                                    transferLineBadge(name: from, color: stop.fromRouteColor)
                                    Image(systemName: "arrow.right")
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)
                                    transferLineBadge(name: to, color: stop.toRouteColor)
                                }
                            }
                            if let boardTime = stop.boardTime {
                                Text("Reprendre · \(ItineraryFormatting.formatTime(boardTime))")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }

            HStack(spacing: 8) {
                legendDot(.red)
                Text(destination.stopName).font(.caption).lineLimit(1)
            }

            if showDetails {
                Divider()
                journeyDetails
            }

            if let payload = mapPayload {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(payload.segments) { segment in
                            HStack(spacing: 4) {
                                Circle().fill(segment.color).frame(width: 8, height: 8)
                                Text(segment.routeName)
                                    .font(.caption2.weight(.semibold))
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(Color(.tertiarySystemFill), in: Capsule())
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 10)
        .padding(.bottom, 22)
        .background(.regularMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .shadow(color: .black.opacity(0.12), radius: 12, y: -2)
        .padding(.horizontal, 10)
        .padding(.bottom, 8)
    }

    @ViewBuilder
    private var journeyDetails: some View {
        switch result.kind {
        case .direct:
            detailRow(time: result.departureTime, title: result.routeName ?? "Direct", subtitle: result.headsign)
        case .transfer:
            ForEach(result.segments) { segment in
                detailRow(time: segment.departureTime, title: segment.routeName, subtitle: segment.headsign)
            }
            if let xfer = result.transferStop {
                Text("Correspondance · \(xfer.name)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        case .transfer2:
            ForEach(result.segments) { segment in
                detailRow(time: segment.departureTime, title: segment.routeName, subtitle: segment.headsign)
            }
        }
    }

    private func detailRow(time: String, title: String, subtitle: String?) -> some View {
        HStack(spacing: 8) {
            Text(ItineraryFormatting.formatTime(time))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 42, alignment: .leading)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.caption.weight(.semibold))
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle).font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func legendDot(_ color: Color) -> some View {
        Circle().fill(color).frame(width: 8, height: 8)
    }

    private func transferLineBadge(name: String, color: Color?) -> some View {
        let bg = (color ?? .blue).darken(by: 0.12)
        return Text(name)
            .font(.caption2.weight(.bold))
            .foregroundStyle(bg.readableTextColor)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(bg, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
    }
}

private struct ItineraryMapPayload: Equatable {
    let segments: [ItineraryMapSegment]
    let annotations: [ItineraryMapStopAnnotation]

    static func == (lhs: ItineraryMapPayload, rhs: ItineraryMapPayload) -> Bool {
        lhs.segments.map(\.id) == rhs.segments.map(\.id)
            && lhs.annotations.map(\.id) == rhs.annotations.map(\.id)
    }
}

// MARK: - MapKit

private struct ItineraryRouteMapView: UIViewRepresentable {
    let payload: ItineraryMapPayload?

    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView()
        map.delegate = context.coordinator
        map.showsCompass = true
        map.pointOfInterestFilter = .excludingAll
        map.mapType = .mutedStandard
        return map
    }

    func updateUIView(_ mapView: MKMapView, context: Context) {
        mapView.delegate = context.coordinator
        context.coordinator.update(mapView: mapView, payload: payload)
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    final class Coordinator: NSObject, MKMapViewDelegate {
        private var payload: ItineraryMapPayload?
        private var renderedPayloadKey: String?

        func update(mapView: MKMapView, payload: ItineraryMapPayload?) {
            let previousKey = self.payload.map(Self.payloadKey(for:))
            self.payload = payload
            let nextKey = payload.map(Self.payloadKey(for:))
            if previousKey != nextKey {
                renderedPayloadKey = nil
            }
            scheduleApply(to: mapView)
        }

        private func scheduleApply(to mapView: MKMapView) {
            applyIfNeeded(to: mapView)
            DispatchQueue.main.async { [weak self, weak mapView] in
                guard let self, let mapView else { return }
                self.applyIfNeeded(to: mapView)
            }
        }

        func applyIfNeeded(to mapView: MKMapView) {
            guard let payload else {
                if mapView.overlays.isEmpty && mapView.annotations.isEmpty { return }
                mapView.removeOverlays(mapView.overlays)
                mapView.removeAnnotations(mapView.annotations)
                renderedPayloadKey = nil
                return
            }
            let key = Self.payloadKey(for: payload)
            guard renderedPayloadKey != key else { return }
            renderedPayloadKey = key
            apply(payload, to: mapView)
        }

        private static func payloadKey(for payload: ItineraryMapPayload) -> String {
            payload.segments
                .map { "\($0.id):\($0.coordinates.count)-\($0.coordinates.first?.latitude ?? 0)-\($0.coordinates.last?.longitude ?? 0)" }
                .joined(separator: "|")
        }

        private func apply(_ payload: ItineraryMapPayload, to mapView: MKMapView) {
            mapView.removeOverlays(mapView.overlays)
            mapView.removeAnnotations(mapView.annotations)

            for (index, segment) in payload.segments.enumerated() {
                guard segment.coordinates.count >= 2 else { continue }
                let uiColor = UIColor(segment.color)

                let outline = ItineraryPolyline(
                    isBorder: true,
                    strokeUIColor: .white,
                    coordinates: segment.coordinates,
                    count: segment.coordinates.count
                )
                let fill = ItineraryPolyline(
                    isBorder: false,
                    strokeUIColor: uiColor,
                    coordinates: segment.coordinates,
                    count: segment.coordinates.count
                )

                mapView.addOverlay(outline, level: .aboveLabels)
                mapView.addOverlay(fill, level: .aboveLabels)
            }

            for annotation in payload.annotations {
                mapView.addAnnotation(ItineraryMapAnnotation(item: annotation))
            }

            let coords = payload.segments.flatMap(\.coordinates) + payload.annotations.map(\.coordinate)
            guard !coords.isEmpty else { return }
            MapCameraFit.apply(
                to: mapView,
                coordinates: coords,
                padding: UIEdgeInsets(top: 70, left: 36, bottom: 210, right: 36),
                animated: false
            )
        }

        func mapViewDidFinishLoadingMap(_ mapView: MKMapView) {
            scheduleApply(to: mapView)
        }

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            if let polyline = overlay as? ItineraryPolyline {
                let renderer = MKPolylineRenderer(polyline: polyline)
                renderer.lineCap = .round
                renderer.lineJoin = .round
                renderer.strokeColor = polyline.strokeUIColor
                renderer.lineWidth = polyline.isBorder ? 8 : 5
                return renderer
            }
            if let polyline = overlay as? MKPolyline {
                let renderer = MKPolylineRenderer(polyline: polyline)
                renderer.lineCap = .round
                renderer.lineJoin = .round
                renderer.strokeColor = .systemBlue
                renderer.lineWidth = 5
                return renderer
            }
            return MKOverlayRenderer(overlay: overlay)
        }

        func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            guard let item = annotation as? ItineraryMapAnnotation else { return nil }

            if item.item.role == .transfer {
                let id = "ItineraryTransferPin"
                let view = mapView.dequeueReusableAnnotationView(withIdentifier: id) as? ItineraryTransferAnnotationView
                    ?? ItineraryTransferAnnotationView(annotation: annotation, reuseIdentifier: id)
                view.annotation = annotation
                view.configure(with: item.item)
                return view
            }

            if item.item.role == .intermediate {
                let id = "ItineraryStopDot"
                let view = mapView.dequeueReusableAnnotationView(withIdentifier: id) as? ItineraryStopDotAnnotationView
                    ?? ItineraryStopDotAnnotationView(annotation: annotation, reuseIdentifier: id)
                view.annotation = annotation
                view.configure(role: .intermediate)
                return view
            }

            let id = "ItineraryPin"
            let view = mapView.dequeueReusableAnnotationView(withIdentifier: id) as? ItineraryStopDotAnnotationView
                ?? ItineraryStopDotAnnotationView(annotation: annotation, reuseIdentifier: id)
            view.annotation = annotation
            view.configure(role: item.item.role)
            return view
        }
    }
}

private final class ItineraryPolyline: MKPolyline {
    var isBorder = false
    var strokeUIColor: UIColor = .systemBlue

    convenience init(
        isBorder: Bool,
        strokeUIColor: UIColor,
        coordinates: [CLLocationCoordinate2D],
        count: Int
    ) {
        self.init(coordinates: coordinates, count: count)
        self.isBorder = isBorder
        self.strokeUIColor = strokeUIColor
    }
}

private final class ItineraryMapAnnotation: NSObject, MKAnnotation {
    let item: ItineraryMapStopAnnotation

    var coordinate: CLLocationCoordinate2D { item.coordinate }
    var title: String? {
        switch item.role {
        case .transfer: item.transferCalloutTitle
        default: item.name
        }
    }
    var subtitle: String? {
        switch item.role {
        case .transfer:
            return item.transferSubtitle
        default:
            if let city = item.city, !city.isEmpty { return city }
            return nil
        }
    }

    init(item: ItineraryMapStopAnnotation) {
        self.item = item
    }
}

private final class ItineraryStopDotAnnotationView: MKAnnotationView {
    private let circle = UIView()

    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        canShowCallout = true
        addSubview(circle)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(role: ItineraryMapStopAnnotation.Role = .intermediate) {
        let size: CGFloat = switch role {
        case .origin, .destination: 20
        case .transfer: 18
        case .intermediate: 14
        }
        let borderWidth: CGFloat = role == .intermediate ? 2 : 2.5

        frame = CGRect(x: 0, y: 0, width: size + 4, height: size + 4)
        centerOffset = CGPoint(x: 0, y: -(size + 4) / 2)

        circle.frame = CGRect(x: 2, y: 2, width: size, height: size)
        circle.backgroundColor = .white
        circle.layer.cornerRadius = size / 2
        circle.layer.borderColor = UIColor.black.cgColor
        circle.layer.borderWidth = borderWidth
        circle.layer.shadowColor = UIColor.black.cgColor
        circle.layer.shadowOpacity = 0.18
        circle.layer.shadowRadius = 2
        circle.layer.shadowOffset = CGSize(width: 0, height: 1)

        switch role {
        case .origin:
            circle.layer.borderColor = UIColor.systemGreen.cgColor
            displayPriority = .required
        case .destination:
            circle.layer.borderColor = UIColor.systemRed.cgColor
            displayPriority = .required
        case .intermediate:
            circle.layer.borderColor = UIColor.black.cgColor
            displayPriority = .defaultLow
        case .transfer:
            circle.layer.borderColor = UIColor.systemOrange.cgColor
            displayPriority = .required
        }

        zPriority = role == .intermediate ? .min : .max
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        configure(role: .intermediate)
    }
}

private final class ItineraryTransferAnnotationView: MKAnnotationView {
    private let ringView = UIView()
    private let incomingDot = UIView()
    private let outgoingDot = UIView()
    private let iconView = UIImageView()

    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        canShowCallout = true
        frame = CGRect(x: 0, y: 0, width: 34, height: 34)
        centerOffset = CGPoint(x: 0, y: -17)
        setupViews()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupViews() {
        ringView.frame = bounds
        ringView.backgroundColor = .white
        ringView.layer.cornerRadius = 17
        ringView.layer.borderWidth = 2
        ringView.layer.borderColor = UIColor.systemOrange.cgColor
        ringView.layer.shadowColor = UIColor.black.cgColor
        ringView.layer.shadowOpacity = 0.18
        ringView.layer.shadowRadius = 3
        ringView.layer.shadowOffset = CGSize(width: 0, height: 1)
        addSubview(ringView)

        incomingDot.frame = CGRect(x: 4, y: 10, width: 10, height: 10)
        incomingDot.layer.cornerRadius = 5
        ringView.addSubview(incomingDot)

        outgoingDot.frame = CGRect(x: 20, y: 10, width: 10, height: 10)
        outgoingDot.layer.cornerRadius = 5
        ringView.addSubview(outgoingDot)

        iconView.frame = CGRect(x: 9, y: 20, width: 16, height: 12)
        iconView.contentMode = .scaleAspectFit
        iconView.tintColor = .systemOrange
        iconView.image = UIImage(systemName: "arrow.triangle.branch")?
            .withConfiguration(UIImage.SymbolConfiguration(pointSize: 10, weight: .bold))
        ringView.addSubview(iconView)
    }

    func configure(with item: ItineraryMapStopAnnotation) {
        incomingDot.backgroundColor = UIColor(item.fromRouteColor ?? .blue)
        outgoingDot.backgroundColor = UIColor(item.toRouteColor ?? .teal)
        displayPriority = .required
        zPriority = .max
        if let from = item.fromRouteName, let to = item.toRouteName {
            detailCalloutAccessoryView = ItineraryTransferCalloutView(
                alightTime: item.alightTime,
                boardTime: item.boardTime,
                fromRouteName: from,
                fromRouteColor: item.fromRouteColor ?? .blue,
                toRouteName: to,
                toRouteColor: item.toRouteColor ?? .teal
            )
        } else {
            detailCalloutAccessoryView = nil
        }
    }
}

private final class ItineraryTransferCalloutView: UIView {
    init(
        alightTime: String?,
        boardTime: String?,
        fromRouteName: String,
        fromRouteColor: Color,
        toRouteName: String,
        toRouteColor: Color
    ) {
        super.init(frame: CGRect(x: 0, y: 0, width: 168, height: 52))
        let root = UIStackView()
        root.axis = .vertical
        root.spacing = 6
        root.translatesAutoresizingMaskIntoConstraints = false
        addSubview(root)
        NSLayoutConstraint.activate([
            root.leadingAnchor.constraint(equalTo: leadingAnchor),
            root.trailingAnchor.constraint(equalTo: trailingAnchor),
            root.topAnchor.constraint(equalTo: topAnchor),
            root.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])

        if alightTime != nil || boardTime != nil {
            let timeLabel = UILabel()
            var parts: [String] = []
            if let alightTime {
                parts.append("↓ \(ItineraryFormatting.formatTime(alightTime))")
            }
            if let boardTime {
                parts.append("↑ \(ItineraryFormatting.formatTime(boardTime))")
            }
            timeLabel.text = parts.joined(separator: "  ")
            timeLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
            timeLabel.textColor = .label
            root.addArrangedSubview(timeLabel)
        }

        let badges = UIStackView()
        badges.axis = .horizontal
        badges.spacing = 6
        badges.alignment = .center
        badges.addArrangedSubview(Self.badge(name: fromRouteName, color: fromRouteColor))
        let arrow = UIImageView(image: UIImage(systemName: "arrow.right"))
        arrow.tintColor = .secondaryLabel
        arrow.setContentHuggingPriority(.required, for: .horizontal)
        badges.addArrangedSubview(arrow)
        badges.addArrangedSubview(Self.badge(name: toRouteName, color: toRouteColor))
        root.addArrangedSubview(badges)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private static func badge(name: String, color: Color) -> UILabel {
        let label = PaddingLabel()
        label.text = name
        label.font = .systemFont(ofSize: 11, weight: .bold)
        label.textColor = UIColor(color.readableTextColor)
        label.backgroundColor = UIColor(color.darken(by: 0.12))
        label.layer.cornerRadius = 4
        label.layer.masksToBounds = true
        label.textAlignment = .center
        label.contentInsets = UIEdgeInsets(top: 2, left: 6, bottom: 2, right: 6)
        return label
    }
}

private final class PaddingLabel: UILabel {
    var contentInsets = UIEdgeInsets.zero

    override func drawText(in rect: CGRect) {
        super.drawText(in: rect.inset(by: contentInsets))
    }

    override var intrinsicContentSize: CGSize {
        let size = super.intrinsicContentSize
        return CGSize(
            width: size.width + contentInsets.left + contentInsets.right,
            height: size.height + contentInsets.top + contentInsets.bottom
        )
    }
}
