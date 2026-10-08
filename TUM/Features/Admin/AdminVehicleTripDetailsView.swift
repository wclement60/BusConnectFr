import SwiftUI
import MapKit

// MARK: - Trip details (VehicleTripDetails.js → MapKit natif)

struct AdminVehicleTripDetailsView: View {
    let request: AdminVehicleTripDetailRequest
    let vehicleRow: AdminMonitoredVehicleRow
    var embeddedInHistory: Bool = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss
    @State private var mapData: AdminVehicleTripMapData?
    @State private var loading = true
    @State private var errorMessage: String?

    private var routeColor: Color {
        Color(hex: mapData?.routeColor ?? request.routeColor ?? "3B82F6") ?? .blue
    }

    private var displayRouteColor: Color {
        routeColor.darken(by: 0.2)
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar

            if loading {
                Spacer()
                ProgressView("Construction du tracé…")
                Spacer()
            } else if let mapData {
                // Mobile React : carte ~60 % haut, arrêts ~40 % bas
                GeometryReader { geo in
                    VStack(spacing: 0) {
                        ZStack(alignment: .bottomLeading) {
                            AdminVehicleTripMapView(
                                rawPath: mapData.rawPath,
                                matchedSegments: mapData.matchedSegments,
                                pathPoints: mapData.pathPoints,
                                stops: mapData.stops,
                                routeColor: mapData.routeColor,
                                isPastTrip: mapData.isPastTrip,
                                colorScheme: colorScheme
                            )
                            .frame(maxWidth: .infinity, maxHeight: .infinity)

                            mapLegend
                                .padding(10)
                        }
                        .frame(height: max(geo.size.height * 0.58, 220))

                        stopsPanel(stops: mapData.stops, routeColor: mapData.routeColor)
                            .frame(height: geo.size.height * 0.42)
                    }
                }
            } else {
                Spacer()
                EmptyStateView(
                    icon: "map",
                    title: "Pas de tracé",
                    subtitle: errorMessage ?? "Aucune position enregistrée pour cette course."
                )
                .padding()
                Spacer()
            }
        }
        .background(Color(.systemGroupedBackground))
        .navigationBarHidden(true)
        .task { await load() }
    }

    private var headerBar: some View {
        HStack(spacing: 10) {
            Text(mapData?.routeShortName ?? request.routeShortName ?? "?")
                .font(.caption.weight(.bold))
                .foregroundStyle(displayRouteColor.readableTextColor)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(displayRouteColor, in: RoundedRectangle(cornerRadius: 8))

            VStack(alignment: .leading, spacing: 1) {
                Text(AdminVehicleMonitoringAPI.tripDestinationLabel(mapData?.headsign ?? request.tripHeadsign))
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Text(vehicleRow.vehicle.displayLabel)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if let start = request.tripStartedAt,
                       !Calendar.current.isDateInToday(start) {
                        Text("·")
                            .foregroundStyle(.tertiary)
                        Text(AdminVehicleMonitoringAPI.formatTripDateTime(start))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Spacer()

            Button { dismiss() } label: {
                Image(systemName: embeddedInHistory ? "chevron.left" : "xmark")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 32, height: 32)
            }
            .accessibilityLabel(embeddedInHistory ? "Retour" : "Fermer")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color(.systemBackground))
    }

    private var mapLegend: some View {
        HStack(spacing: 12) {
            legendItem(color: displayRouteColor, label: "Tracé", style: .line)
            legendItem(color: displayRouteColor, label: "Passage", style: .dot)
            legendItem(color: .black, label: "Arrêt", style: .ring)
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.ultraThinMaterial, in: Capsule())
    }

    private enum LegendStyle { case line, dot, ring }

    private func legendItem(color: Color, label: String, style: LegendStyle) -> some View {
        HStack(spacing: 5) {
            Group {
                switch style {
                case .line:
                    Capsule().fill(color).frame(width: 12, height: 3)
                case .dot:
                    Circle().fill(color).frame(width: 6, height: 6)
                case .ring:
                    Circle()
                        .fill(Color.white)
                        .overlay(Circle().strokeBorder(color, lineWidth: 2))
                        .frame(width: 9, height: 9)
                }
            }
            Text(label)
        }
    }

    private func stopsPanel(stops: [AdminTripMapStop], routeColor: String) -> some View {
        let badgeColor = (Color(hex: routeColor) ?? .blue).darken(by: 0.2)

        return VStack(spacing: 0) {
            HStack {
                Text("Arrêts")
                    .font(.caption.weight(.semibold))
                Text("· \(stops.count)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                if let count = mapData?.pathPoints.count, count > 0 {
                    Text("\(count) pts")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)

            Divider()

            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(stops) { stop in
                        HStack(alignment: .center, spacing: 10) {
                            Text("\(stop.sequence)")
                                .font(.caption2.weight(.semibold).monospacedDigit())
                                .foregroundStyle(badgeColor.readableTextColor)
                                .frame(width: 20, height: 20)
                                .background(badgeColor, in: Circle())

                            VStack(alignment: .leading, spacing: 2) {
                                Text(stop.name)
                                    .font(.subheadline)
                                    .lineLimit(2)
                                AdminTripStopTimesView(
                                    scheduledTime: stop.scheduledTime,
                                    actualTime: stop.actualTime,
                                    delayMinutes: stop.delayMinutes,
                                    hasRealtime: stop.hasRealtime,
                                    primaryFont: .caption.monospacedDigit()
                                )
                            }
                            Spacer(minLength: 0)
                            if stop.hasRealtime, let delay = stop.delayMinutes {
                                AdminTripStopDelayBadge(delayMinutes: delay)
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)

                        if stop.sequence != stops.last?.sequence {
                            Divider().padding(.leading, 44)
                        }
                    }
                }
            }
            .background(Color(.secondarySystemGroupedBackground))
        }
    }

    private func load() async {
        loading = true
        defer { loading = false }
        mapData = await AdminVehicleMonitoringAPI.loadTripMapData(for: request)
        if mapData == nil {
            errorMessage = "Vérifiez que le monitoring est actif pour ce réseau."
        }
    }
}

// MARK: - MapKit

private final class TripPathPointAnnotation: NSObject, MKAnnotation {
    let coordinate: CLLocationCoordinate2D
    let timeLabel: String
    var title: String?
    var subtitle: String?

    init(point: AdminTripPathPoint) {
        coordinate = point.coordinate
        timeLabel = point.timeLabel
        title = AdminVehicleMonitoringAPI.pathPointDetailLabel(point.timestamp)
        subtitle = "Passage GPS"
    }
}

private final class TripStopAnnotation: NSObject, MKAnnotation {
    let coordinate: CLLocationCoordinate2D
    var title: String?
    var subtitle: String?
    let isPast: Bool

    init(stop: AdminTripMapStop, isPast: Bool) {
        coordinate = stop.coordinate
        title = stop.name
        if stop.hasRealtime, let actual = stop.actualTime {
            subtitle = AdminVehicleMonitoringAPI.formatGTFSTimeShort(actual)
        } else {
            subtitle = stop.scheduledTime.map { AdminVehicleMonitoringAPI.formatGTFSTimeShort($0) }
        }
        self.isPast = isPast
    }
}

private final class TripStopAnnotationView: MKAnnotationView {
    static let reuseId = "TripStop"
    private let dotSize: CGFloat = 11

    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        canShowCallout = true
        calloutOffset = CGPoint(x: 0, y: -4)
        backgroundColor = .clear
        centerOffset = .zero
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func configure() {
        subviews.forEach { $0.removeFromSuperview() }

        frame = CGRect(x: 0, y: 0, width: dotSize, height: dotSize)
        bounds = CGRect(origin: .zero, size: frame.size)

        let dot = UIView(frame: bounds)
        dot.backgroundColor = .white
        dot.layer.cornerRadius = dotSize / 2
        dot.layer.borderColor = UIColor.black.cgColor
        dot.layer.borderWidth = 2.5
        addSubview(dot)
    }
}

private final class TripPathPointAnnotationView: MKAnnotationView {
    static let reuseId = "TripPathPoint"
    private let dotSize: CGFloat = 8

    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        canShowCallout = true
        calloutOffset = CGPoint(x: 0, y: -2)
        backgroundColor = .clear
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func configure(color: UIColor, timeLabel: String, traitCollection: UITraitCollection) {
        subviews.forEach { $0.removeFromSuperview() }

        let showTime = !timeLabel.isEmpty && timeLabel != "·"
        let font = UIFont.monospacedDigitSystemFont(ofSize: 9, weight: .semibold)
        let textWidth = showTime
            ? ceil((timeLabel as NSString).size(withAttributes: [.font: font]).width)
            : 0
        let labelHeight: CGFloat = showTime ? 11 : 0
        let gap: CGFloat = showTime ? 2 : 0
        let width = max(dotSize + 4, textWidth + 4)
        let height = dotSize + gap + labelHeight

        frame = CGRect(x: 0, y: 0, width: width, height: height)
        bounds = CGRect(origin: .zero, size: frame.size)

        let dotX = (width - dotSize) / 2
        let dot = UIView(frame: CGRect(x: dotX, y: 0, width: dotSize, height: dotSize))
        dot.backgroundColor = color
        dot.layer.cornerRadius = dotSize / 2
        dot.layer.borderColor = UIColor.white.withAlphaComponent(0.95).cgColor
        dot.layer.borderWidth = 2
        addSubview(dot)

        if showTime {
            let label = UILabel(frame: CGRect(x: 0, y: dotSize + gap, width: width, height: labelHeight))
            label.text = timeLabel
            label.font = font
            label.textColor = traitCollection.userInterfaceStyle == .dark ? .white : .black
            label.textAlignment = .center
            applyMapLabelShadow(to: label.layer, darkMode: traitCollection.userInterfaceStyle == .dark)
            addSubview(label)
        }

        // Ancre = centre du point GPS (coords réelles lat/lon)
        centerOffset = CGPoint(x: 0, y: (height / 2) - (dotSize / 2))
    }

    private func applyMapLabelShadow(to layer: CALayer, darkMode: Bool) {
        layer.shadowColor = (darkMode ? UIColor.black : UIColor.white).cgColor
        layer.shadowOffset = .zero
        layer.shadowRadius = 2
        layer.shadowOpacity = darkMode ? 0.55 : 0.85
    }
}

private final class LayoutAwareMapView: MKMapView {
    var onValidLayout: (() -> Void)?
    var onAppearanceChange: (() -> Void)?

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 10, bounds.height > 10 else { return }
        onValidLayout?()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        guard traitCollection.userInterfaceStyle != previousTraitCollection?.userInterfaceStyle else { return }
        onAppearanceChange?()
    }
}

private enum AdminTripMapStyle {
    static func routeColor(hex: String) -> UIColor {
        UIColor((Color(hex: hex) ?? .blue).darken(by: 0.2))
    }
}

private struct AdminVehicleTripMapView: UIViewRepresentable {
    let rawPath: [CLLocationCoordinate2D]
    let matchedSegments: [[CLLocationCoordinate2D]]
    let pathPoints: [AdminTripPathPoint]
    let stops: [AdminTripMapStop]
    let routeColor: String
    let isPastTrip: Bool
    let colorScheme: ColorScheme

    func makeUIView(context: Context) -> MKMapView {
        let map = LayoutAwareMapView()
        map.delegate = context.coordinator
        map.showsCompass = false
        map.pointOfInterestFilter = .excludingAll
        map.onValidLayout = { [weak map] in
            guard let map else { return }
            context.coordinator.applyIfNeeded(to: map)
        }
        map.onAppearanceChange = { [weak map] in
            guard let map else { return }
            context.coordinator.refreshStyles(on: map)
        }
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        if let layoutMap = map as? LayoutAwareMapView {
            layoutMap.onValidLayout = { [weak layoutMap] in
                guard let layoutMap else { return }
                context.coordinator.applyIfNeeded(to: layoutMap)
            }
            layoutMap.onAppearanceChange = { [weak layoutMap] in
                guard let layoutMap else { return }
                context.coordinator.refreshStyles(on: layoutMap)
            }
        }
        context.coordinator.update(
            map: map,
            rawPath: rawPath,
            matchedSegments: matchedSegments,
            pathPoints: pathPoints,
            stops: stops,
            routeColor: routeColor,
            isPastTrip: isPastTrip,
            colorScheme: colorScheme
        )
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator: NSObject, MKMapViewDelegate {
        private struct Payload {
            let rawPath: [CLLocationCoordinate2D]
            let matchedSegments: [[CLLocationCoordinate2D]]
            let pathPoints: [AdminTripPathPoint]
            let stops: [AdminTripMapStop]
            let routeColor: String
            let isPastTrip: Bool
        }

        private var payload: Payload?
        private var payloadKey: String?
        private var renderedKey: String?
        private var routeUIColor: UIColor = .systemBlue
        private var colorScheme: ColorScheme = .light

        func update(
            map: MKMapView,
            rawPath: [CLLocationCoordinate2D],
            matchedSegments: [[CLLocationCoordinate2D]],
            pathPoints: [AdminTripPathPoint],
            stops: [AdminTripMapStop],
            routeColor: String,
            isPastTrip: Bool,
            colorScheme: ColorScheme
        ) {
            self.colorScheme = colorScheme
            let key = "\(rawPath.count)-\(matchedSegments.count)-\(pathPoints.count)-\(stops.count)-\(routeColor)-\(isPastTrip)-\(colorScheme)"
            if payloadKey != key {
                payloadKey = key
                renderedKey = nil
            }
            payload = Payload(
                rawPath: rawPath,
                matchedSegments: matchedSegments,
                pathPoints: pathPoints,
                stops: stops,
                routeColor: routeColor,
                isPastTrip: isPastTrip
            )
            applyIfNeeded(to: map)
        }

        func applyIfNeeded(to map: MKMapView) {
            guard map.bounds.width > 10, map.bounds.height > 10 else { return }
            guard let payload, let payloadKey else { return }
            guard renderedKey != payloadKey else { return }

            renderedKey = payloadKey
            apply(to: map, payload: payload)
        }

        private func apply(to map: MKMapView, payload: Payload) {
            routeUIColor = AdminTripMapStyle.routeColor(hex: payload.routeColor)
            map.removeOverlays(map.overlays)
            map.removeAnnotations(map.annotations)

            let lineSegments = payload.matchedSegments.filter { $0.count >= 2 }
            // Tracé : shape GTFS + MKDirections (matched) ; points GPS bruts inchangés
            let segmentsToDraw: [[CLLocationCoordinate2D]]
            if !lineSegments.isEmpty {
                segmentsToDraw = lineSegments
            } else if payload.rawPath.count >= 2 {
                segmentsToDraw = [payload.rawPath]
            } else {
                segmentsToDraw = []
            }

            for (index, segment) in segmentsToDraw.enumerated() {
                let polyline = MKPolyline(coordinates: segment, count: segment.count)
                polyline.title = "line-\(index)"
                map.addOverlay(polyline)
            }

            let sampled = samplePathPoints(payload.pathPoints, maxCount: 48)
            for point in sampled {
                map.addAnnotation(TripPathPointAnnotation(point: point))
            }

            for stop in payload.stops {
                map.addAnnotation(TripStopAnnotation(stop: stop, isPast: payload.isPastTrip))
            }

            var fitCoords = segmentsToDraw.flatMap { $0 }
            fitCoords.append(contentsOf: sampled.map(\.coordinate))
            fitCoords.append(contentsOf: payload.stops.map(\.coordinate))
            fitRegion(on: map, coords: fitCoords)
        }

        func refreshStyles(on map: MKMapView) {
            renderedKey = nil
            applyIfNeeded(to: map)
        }

        func mapView(_ mapView: MKMapView, didAdd views: [MKAnnotationView]) {
            applyIfNeeded(to: mapView)
        }

        func mapViewDidFinishLoadingMap(_ mapView: MKMapView) {
            applyIfNeeded(to: mapView)
        }

        private func samplePathPoints(_ points: [AdminTripPathPoint], maxCount: Int) -> [AdminTripPathPoint] {
            guard points.count > maxCount, maxCount > 2 else { return points }
            var result: [AdminTripPathPoint] = [points[0]]
            let step = Double(points.count - 2) / Double(maxCount - 2)
            var i = step
            while Int(i) < points.count - 1 {
                result.append(points[Int(i)])
                i += step
            }
            result.append(points[points.count - 1])
            return result
        }

        func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            if let path = annotation as? TripPathPointAnnotation {
                let view = mapView.dequeueReusableAnnotationView(withIdentifier: TripPathPointAnnotationView.reuseId)
                    as? TripPathPointAnnotationView
                    ?? TripPathPointAnnotationView(annotation: path, reuseIdentifier: TripPathPointAnnotationView.reuseId)
                view.annotation = path
                view.configure(
                    color: routeUIColor,
                    timeLabel: path.timeLabel,
                    traitCollection: mapView.traitCollection
                )
                return view
            }

            if let stop = annotation as? TripStopAnnotation {
                let view = mapView.dequeueReusableAnnotationView(withIdentifier: TripStopAnnotationView.reuseId)
                    as? TripStopAnnotationView
                    ?? TripStopAnnotationView(annotation: stop, reuseIdentifier: TripStopAnnotationView.reuseId)
                view.annotation = stop
                view.configure()
                return view
            }

            return nil
        }

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            guard let polyline = overlay as? MKPolyline else {
                return MKOverlayRenderer(overlay: overlay)
            }
            let renderer = MKPolylineRenderer(polyline: polyline)
            renderer.strokeColor = routeUIColor.withAlphaComponent(0.92)
            renderer.lineWidth = 4
            renderer.lineCap = .round
            renderer.lineJoin = .round
            return renderer
        }

        private func fitRegion(on map: MKMapView, coords: [CLLocationCoordinate2D]) {
            let valid = coords.filter { CLLocationCoordinate2DIsValid($0) }
            guard !valid.isEmpty else { return }
            var rect = MKMapRect.null
            for c in valid {
                let p = MKMapPoint(c)
                let r = MKMapRect(x: p.x, y: p.y, width: 0.1, height: 0.1)
                rect = rect.isNull ? r : rect.union(r)
            }
            map.setVisibleMapRect(
                rect,
                edgePadding: UIEdgeInsets(top: 56, left: 36, bottom: 56, right: 36),
                animated: false
            )
        }
    }
}

// MARK: - Horaires arrêt (théorique + temps réel, aligné surveillance journalière / bus-connect)

struct AdminTripStopTimesView: View {
    let scheduledTime: String?
    let actualTime: String?
    let delayMinutes: Int?
    let hasRealtime: Bool
    var primaryFont: Font = .caption2

    var body: some View {
        HStack(spacing: 6) {
            if hasRealtime, let delay = delayMinutes, delay != 0,
               let scheduled = scheduledTime, let actual = actualTime {
                Text(AdminVehicleMonitoringAPI.formatGTFSTimeShort(scheduled))
                    .font(primaryFont)
                    .strikethrough()
                    .foregroundStyle(.secondary)
                Text(AdminVehicleMonitoringAPI.formatGTFSTimeShort(actual))
                    .font(primaryFont.weight(.semibold))
                    .foregroundStyle(delayColor(delay))
            } else if let scheduled = scheduledTime, !scheduled.isEmpty {
                Text(AdminVehicleMonitoringAPI.formatGTFSTimeShort(scheduled))
                    .font(primaryFont)
                    .foregroundStyle(hasRealtime && delayMinutes == 0 ? .green : .secondary)
                    .fontWeight(hasRealtime && delayMinutes == 0 ? .semibold : .regular)
            }
        }
    }

    private func delayColor(_ delay: Int) -> Color {
        if delay == 0 { return .green }
        if delay > 0 { return .red }
        return .orange
    }
}

struct AdminTripStopDelayBadge: View {
    let delayMinutes: Int

    var body: some View {
        Text(delayMinutes == 0 ? "✓" : "\(delayMinutes > 0 ? "+" : "")\(delayMinutes)min")
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(backgroundColor, in: Capsule())
            .foregroundStyle(foregroundColor)
    }

    private var backgroundColor: Color {
        if delayMinutes == 0 { return Color.green.opacity(0.15) }
        if delayMinutes > 0 { return Color.red.opacity(0.15) }
        return Color.orange.opacity(0.15)
    }

    private var foregroundColor: Color {
        if delayMinutes == 0 { return .green }
        if delayMinutes > 0 { return .red }
        return .orange
    }
}
