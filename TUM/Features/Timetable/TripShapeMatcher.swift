import CoreLocation
import Foundation

/// Position d'un véhicule le long du tracé GTFS de sa course.
///
/// La timeline jugeait « avant / après un arrêt » en projetant le GPS sur la
/// **droite** reliant deux arrêts consécutifs. Cette droite n'est pas la route :
/// dans une côte en lacet, un bus qui n'a pas encore atteint l'arrêt se projette
/// déjà après lui (arrêt grisé à tort) ; sur un demi-tour, le bus qui repasse
/// près du début de la course colle géométriquement à un segment déjà parcouru
/// (icône ramenée en arrière).
///
/// Le tracé réel lève les deux ambiguïtés : chaque arrêt reçoit une abscisse
/// curviligne (distance parcourue depuis le début de la course), et comparer
/// deux abscisses répond exactement à la question. Un arrêt desservi deux fois
/// ou une rue empruntée à l'aller et au retour portent deux abscisses
/// distinctes — ce que des index d'arrêts ne savent pas distinguer.
struct TripShapeMatcher {
    /// Écart perpendiculaire au-delà duquel le bus n'est pas sur ce tracé
    /// (déviation, GPS aberrant) : on préfère alors ne rien conclure.
    static let maxLateralMeters: CLLocationDistance = 80
    /// Marge avant de déclarer un arrêt franchi (bruit GPS au poteau).
    static let passedMarginMeters: CLLocationDistance = 15
    /// Écart à l'abscisse d'un arrêt qui vaut « le bus est passé par là ». Arme
    /// le plancher : un saut de projection par-dessus un arrêt ne l'arme pas.
    static let servedStopWindowMeters: CLLocationDistance = 40

    struct Match {
        /// Distance parcourue depuis le début du tracé, en mètres.
        let offset: CLLocationDistance
        /// Écart perpendiculaire entre le GPS et le tracé.
        let lateral: CLLocationDistance
    }

    /// Position attendue du bus, qui départage deux projections aussi bonnes
    /// géométriquement. Les tolérances bornent le « saut » admis sans pénalité :
    /// large vers l'avant (le bus roule), étroite vers l'arrière (une course ne
    /// recule pas). Au-delà, l'écart pénalise le score sans exclure le candidat,
    /// pour qu'une attente erronée finisse toujours par se corriger.
    struct Expectation {
        let offset: CLLocationDistance
        let forwardSlack: CLLocationDistance
        let backwardSlack: CLLocationDistance
        /// Abscisse en deçà de laquelle le bus ne peut plus redescendre : celle
        /// du dernier arrêt devant lequel il est physiquement passé. Un arrêt
        /// desservi est un fait acquis, pas une estimation — c'est le seul
        /// plancher dur, tout le reste de l'attente se contente de pénaliser.
        let backwardFloor: CLLocationDistance?
        /// Bus déjà arrivé au terminus : plus rien derrière lui n'est plausible
        /// sur cette course, et une projection au début du tracé décrit la
        /// suivante.
        let isTerminal: Bool

        init(
            offset: CLLocationDistance,
            forwardSlack: CLLocationDistance,
            backwardSlack: CLLocationDistance,
            backwardFloor: CLLocationDistance? = nil,
            isTerminal: Bool = false
        ) {
            self.offset = offset
            self.forwardSlack = forwardSlack
            self.backwardSlack = backwardSlack
            self.backwardFloor = backwardFloor
            self.isTerminal = isTerminal
        }
    }

    /// Abscisse de chaque arrêt de la course, même ordre que la liste d'arrêts
    /// fournie. `nil` quand l'arrêt n'a pas de coordonnées ou ne colle pas au
    /// tracé.
    let stopOffsets: [CLLocationDistance?]
    /// Nombre d'arrêts indexés — les abscisses ne valent que pour cette liste.
    var stopCount: Int { stopOffsets.count }
    /// Abscisse du terminus : au-delà, la course est faite.
    var lastStopOffset: CLLocationDistance? { stopOffsets.compactMap { $0 }.last }
    /// Écart moyen entre les arrêts et le tracé — sert à choisir le meilleur
    /// tracé quand la base en renvoie plusieurs variantes.
    let fitMeters: Double

    private let xs: [Double]
    private let ys: [Double]
    /// `cumulative[i]` = distance du début du tracé jusqu'au point `i`.
    private let cumulative: [Double]
    private let originLat: Double
    private let originLon: Double
    private let metersPerDegreeLat: Double
    private let metersPerDegreeLon: Double

    // MARK: - Construction

    /// Choisit, parmi les tracés renvoyés par la base, celui qui colle le mieux
    /// aux arrêts de la course : le repli « ligne » en renvoie un par variante.
    static func best(
        shapes: [[CLLocationCoordinate2D]],
        stops: [CLLocationCoordinate2D?]
    ) -> TripShapeMatcher? {
        var best: TripShapeMatcher?
        for shape in shapes {
            guard let candidate = TripShapeMatcher(shape: shape, stops: stops) else { continue }
            if best == nil || candidate.fitMeters < (best?.fitMeters ?? .greatestFiniteMagnitude) {
                best = candidate
            }
        }
        return best
    }

    init?(shape: [CLLocationCoordinate2D], stops: [CLLocationCoordinate2D?]) {
        guard shape.count >= 2, stops.count >= 2 else { return nil }
        let known = stops.compactMap { $0 }
        guard known.count >= 2 else { return nil }

        // Plan local métrique : sur l'emprise d'une ligne de bus l'erreur est
        // négligeable, et ça évite des milliers d'appels Haversine par position.
        let origin = shape[0]
        let mPerLat = 111_132.0
        let mPerLon = 111_320.0 * cos(origin.latitude * .pi / 180)
        let toPlanar: ([CLLocationCoordinate2D]) -> (xs: [Double], ys: [Double], cumulative: [Double]) = { points in
            var xs: [Double] = []
            var ys: [Double] = []
            xs.reserveCapacity(points.count)
            ys.reserveCapacity(points.count)
            for point in points {
                xs.append((point.longitude - origin.longitude) * mPerLon)
                ys.append((point.latitude - origin.latitude) * mPerLat)
            }
            var cumulative: [Double] = [0]
            cumulative.reserveCapacity(points.count)
            for i in 1..<points.count {
                cumulative.append(cumulative[i - 1] + hypot(xs[i] - xs[i - 1], ys[i] - ys[i - 1]))
            }
            return (xs, ys, cumulative)
        }

        var points = shape
        var geometry = toPlanar(points)
        guard let totalLength = geometry.cumulative.last, totalLength > 50 else { return nil }

        // Le tracé peut arriver dans le sens inverse de la course (shape partagé
        // entre les deux sens, repli « ligne ») : on le retourne si le premier
        // arrêt tombe après le dernier.
        if let firstStop = known.first, let lastStop = known.last {
            let a = Self.project(
                point: firstStop, origin: origin,
                mPerLat: mPerLat, mPerLon: mPerLon, geometry: geometry, minOffset: 0
            )
            let b = Self.project(
                point: lastStop, origin: origin,
                mPerLat: mPerLat, mPerLon: mPerLon, geometry: geometry, minOffset: 0
            )
            if let a, let b, a.offset > b.offset {
                points.reverse()
                geometry = toPlanar(points)
            }
        }

        // Abscisses des arrêts, en avançant le long du tracé : c'est cette
        // progression imposée qui donne deux abscisses distinctes à un arrêt
        // desservi deux fois par la même course.
        var offsets: [CLLocationDistance?] = []
        offsets.reserveCapacity(stops.count)
        var minOffset: Double = 0
        var lateralSum: Double = 0
        var lateralCount = 0
        var goodFits = 0
        for stop in stops {
            guard let stop else {
                offsets.append(nil)
                continue
            }
            guard let match = Self.project(
                point: stop, origin: origin,
                mPerLat: mPerLat, mPerLon: mPerLon, geometry: geometry, minOffset: minOffset
            ), match.lateral <= 250 else {
                offsets.append(nil)
                continue
            }
            offsets.append(match.offset)
            minOffset = match.offset
            lateralSum += match.lateral
            lateralCount += 1
            if match.lateral <= 120 { goodFits += 1 }
        }

        // Tracé qui ne correspond pas à cette course (mauvaise variante, shape
        // d'une autre branche) : mieux vaut pas de tracé du tout que de fausses
        // abscisses. La timeline retombe alors sur les segments droits.
        guard lateralCount >= 2, Double(goodFits) >= Double(known.count) * 0.7 else { return nil }

        self.xs = geometry.xs
        self.ys = geometry.ys
        self.cumulative = geometry.cumulative
        self.originLat = origin.latitude
        self.originLon = origin.longitude
        self.metersPerDegreeLat = mPerLat
        self.metersPerDegreeLon = mPerLon
        self.stopOffsets = offsets
        self.fitMeters = lateralSum / Double(lateralCount)
    }

    // MARK: - Position du véhicule

    /// Écart latéral max quand on a déjà une abscisse attendue : le bus peut
    /// longer une rue déjà vue (2ᵉ passage sans arrêt) en s'écartant un peu du
    /// shape GTFS ; sans ça le match retombait sur le 1ᵉʳ passage (≤ 80 m) et
    /// remontait Juillet / Gare alors qu'ils étaient déjà desservis.
    static let maxLateralMetersWithExpectation: CLLocationDistance = 140

    /// Projette le GPS sur le tracé. `expected` départage les projections
    /// multiples (même rue à l'aller puis au retour / 2ᵉ passage sans arrêt).
    /// Arrêts déjà longés = plancher dur ; progression fine = pénalité de score
    /// (sinon cul-de-sac A1 Seuris : l'aller est exclu et le retour gagne).
    func match(_ coord: CLLocationCoordinate2D, expected: Expectation?) -> Match? {
        let x = (coord.longitude - originLon) * metersPerDegreeLon
        let y = (coord.latitude - originLat) * metersPerDegreeLat
        let maxLateral = expected == nil
            ? Self.maxLateralMeters
            : Self.maxLateralMetersWithExpectation
        // Plancher dur = arrêts déjà longés seulement. La progression récente
        // se gère au score : sur un cul-de-sac (A1 Seuris) aller et retour ont
        // les mêmes coords — exclure l'aller dès l'approche du poteau forçait
        // le retour et téléportait l'icône vers Marie Bray.
        let hardFloor = expected?.backwardFloor ?? 0
        var best: Match?
        var bestScore = Double.greatestFiniteMagnitude
        for i in 0..<(xs.count - 1) {
            let segment = cumulative[i + 1] - cumulative[i]
            let dx = xs[i + 1] - xs[i]
            let dy = ys[i + 1] - ys[i]
            var t: Double = 0
            if segment > 0 {
                let length2 = dx * dx + dy * dy
                if length2 > 0 {
                    t = min(1, max(0, ((x - xs[i]) * dx + (y - ys[i]) * dy) / length2))
                }
            }
            let lateral = hypot(x - (xs[i] + dx * t), y - (ys[i] + dy * t))
            guard lateral <= maxLateral else { continue }
            let offset = cumulative[i] + segment * t
            // Course terminée : un bus qui repasse près du début de la ligne
            // roule sur sa course suivante. Mieux vaut ne rien conclure que de
            // remonter l'icône au premier arrêt (aller-retour à chaque tick).
            // Slack large ici : le bruit GPS au poteau d'arrivée (~50–100 m)
            // ne doit pas faire disparaître l'icône ; seul un vrai retour vers
            // le début de la ligne est exclu.
            if let expected, expected.isTerminal,
               offset < expected.offset - max(expected.backwardSlack, 200) {
                continue
            }
            // A2 Bateliers après Grégoire : latéral parfait sur un arrêt déjà
            // longé — exclu. Pas la progression fine (cf. hardFloor).
            if offset < hardFloor { continue }
            var score = lateral
            if let expected {
                let delta = offset - expected.offset
                if delta >= 0 {
                    // Trou GPS : au-delà de la tolérance, avance coûteuse.
                    score += max(0, delta - expected.forwardSlack) / 3
                    // Dans la tolérance : préférer rester près de l'attente.
                    // Sinon +144 m sur le retour d'un cul-de-sac (latéral 0,
                    // slack 400 m) battait l'aller à −110 m (A1 Seuris).
                    score += min(delta, expected.forwardSlack) / 1.25
                } else {
                    // Reculer, non : passé le bruit GPS, chaque mètre en arrière
                    // coûte un mètre d'écart à la route. Sans cette asymétrie, un
                    // bus qui vient de quitter un arrêt par une route qui s'écarte
                    // du tracé était rendu ~100 m en amont, donc *avant* l'arrêt
                    // qu'il venait de desservir (Seuris rouvert, icône remontée
                    // vers Hôpital).
                    score += max(0, -delta - expected.backwardSlack)
                }
            }
            if score < bestScore {
                bestScore = score
                best = Match(offset: offset, lateral: lateral)
            }
        }
        return best
    }

    /// Progression en « index d'arrêt + fraction de segment », comme l'attend la
    /// timeline. La fraction suit la distance réellement parcourue sur la route.
    func stopProgress(atOffset offset: CLLocationDistance) -> Double? {
        var previous: (index: Int, offset: CLLocationDistance)?
        for (index, value) in stopOffsets.enumerated() {
            guard let value else { continue }
            if value > offset {
                guard let previous else { return Double(index) }
                let span = value - previous.offset
                guard span > 1 else { return Double(index) }
                let fraction = min(1, max(0, (offset - previous.offset) / span))
                return Double(previous.index) + fraction * Double(index - previous.index)
            }
            previous = (index, value)
        }
        guard let previous else { return nil }
        return Double(previous.index)
    }

    /// Arrêt vers lequel roule le bus : le premier qu'il n'a pas franchi.
    /// `nil` au-delà du dernier arrêt connu. Même marge que `hasPassed`, pour que
    /// l'icône et le grisage des arrêts ne puissent pas se contredire.
    func nextStopIndex(atOffset offset: CLLocationDistance) -> Int? {
        for (index, value) in stopOffsets.enumerated() {
            guard let value else { continue }
            if value >= offset - Self.passedMarginMeters { return index }
        }
        return nil
    }

    /// Plancher armé par cette abscisse : le bus ne pourra plus être replacé
    /// derrière un arrêt déjà franchi sur le tracé.
    ///
    /// 1) Tout arrêt dont l'abscisse est clairement derrière le bus
    ///    (`offset > stop + marge`) arme le plancher — indispensable sur les
    ///    lignes qui **repassent** devant un arrêt sans s'y arrêter.
    /// 2) Bus **au poteau ou juste après** (pas encore en approche) : plancher
    ///    = abscisse de l'arrêt. Armer dès ±40 m poussait l'icône au-delà
    ///    pendant « à l'arrêt », et un bus à ~40 m devant était marqué passé.
    ///
    /// Le terminus est exclu : `isTerminal` couvre déjà ce cas, et un plancher
    /// au poteau d'arrivée rejetterait le bruit GPS autour de l'arrivée.
    func servedStopFloor(atOffset offset: CLLocationDistance) -> CLLocationDistance? {
        let terminus = lastStopOffset
        var best: CLLocationDistance?
        for value in stopOffsets.compactMap({ $0 }) {
            if let terminus, value >= terminus - 1 { continue }
            // Arrêt franchi le long du tracé.
            if value < offset - Self.passedMarginMeters {
                let floor = value + Self.passedMarginMeters
                best = max(best ?? floor, floor)
                continue
            }
            // Au poteau / juste après uniquement — pas encore en approche
            // (`offset` encore franchement avant `value`).
            if offset >= value - Self.passedMarginMeters,
               offset <= value + Self.servedStopWindowMeters {
                best = max(best ?? value, value)
            }
        }
        return best
    }

    /// Le bus a-t-il franchi cet arrêt ? `nil` quand l'arrêt n'a pas d'abscisse.
    func hasPassed(stopIndex: Int, offset: CLLocationDistance) -> Bool? {
        guard stopIndex >= 0, stopIndex < stopOffsets.count,
              let stopOffset = stopOffsets[stopIndex] else { return nil }
        return stopOffset < offset - Self.passedMarginMeters
    }

    // MARK: - Géométrie

    private static func project(
        point: CLLocationCoordinate2D,
        origin: CLLocationCoordinate2D,
        mPerLat: Double,
        mPerLon: Double,
        geometry: (xs: [Double], ys: [Double], cumulative: [Double]),
        minOffset: Double
    ) -> (offset: Double, lateral: Double)? {
        let x = (point.longitude - origin.longitude) * mPerLon
        let y = (point.latitude - origin.latitude) * mPerLat
        var bestLateral = Double.greatestFiniteMagnitude
        var bestOffset: Double = 0
        for i in 0..<(geometry.xs.count - 1) {
            guard geometry.cumulative[i + 1] >= minOffset else { continue }
            let segment = geometry.cumulative[i + 1] - geometry.cumulative[i]
            let dx = geometry.xs[i + 1] - geometry.xs[i]
            let dy = geometry.ys[i + 1] - geometry.ys[i]
            var t: Double = 0
            let length2 = dx * dx + dy * dy
            if length2 > 0 {
                t = min(1, max(0, ((x - geometry.xs[i]) * dx + (y - geometry.ys[i]) * dy) / length2))
            }
            let offset = geometry.cumulative[i] + segment * t
            guard offset >= minOffset - 1 else { continue }
            let lateral = hypot(x - (geometry.xs[i] + dx * t), y - (geometry.ys[i] + dy * t))
            if lateral < bestLateral {
                bestLateral = lateral
                bestOffset = offset
            }
        }
        guard bestLateral < .greatestFiniteMagnitude else { return nil }
        return (bestOffset, bestLateral)
    }
}

/// Tracé + position du bus dessus, résolus une fois puis partagés.
///
/// Chaque rangée de timeline et chaque point de la carte pose la même question
/// (« cet arrêt est-il derrière le bus ? ») : sans cet emballage, chacune
/// reprojetterait le GPS sur les milliers de points du tracé.
struct TripShapeFix {
    let matcher: TripShapeMatcher
    /// Distance parcourue par le bus depuis le début du tracé.
    let offset: CLLocationDistance
    /// Écart perpendiculaire entre le GPS et le tracé.
    let lateral: CLLocationDistance
    /// `true` quand on a figé l'abscisse faute de segment admissible (GPS hors
    /// tracé sous contrainte) — ne doit pas armer davantage le plancher.
    let isHeld: Bool

    /// Le tracé indexe-t-il bien cette liste d'arrêts ? Les abscisses sont
    /// posées sur un ordre précis : appliquées à une autre liste, elles
    /// désigneraient les mauvais arrêts.
    func matches(stopCount: Int) -> Bool { matcher.stopCount == stopCount }

    func hasPassed(stopIndex: Int) -> Bool? {
        matcher.hasPassed(stopIndex: stopIndex, offset: offset)
    }

    /// Progression en « index d'arrêt + fraction de segment ».
    var stopProgress: Double? { matcher.stopProgress(atOffset: offset) }

    /// Premier arrêt non franchi.
    var nextStopIndex: Int? { matcher.nextStopIndex(atOffset: offset) }

    /// Plancher anti-recul armé par cette position, à mémoriser avec elle.
    var servedStopFloor: CLLocationDistance? {
        isHeld ? nil : matcher.servedStopFloor(atOffset: offset)
    }
}

extension TripShapeMatcher {
    struct Sample {
        let coordinate: CLLocationCoordinate2D
        /// Direction of travel, clockwise from geographic north.
        let bearing: Double
    }

    /// Samples distance along the oriented shape in O(log n), without building
    /// a sub-polyline on each animation frame. The local tangent spans 20 metres.
    func sample(atOffset offset: CLLocationDistance) -> Sample? {
        guard offset.isFinite, let length = cumulative.last,
              length.isFinite, length > 0,
              let point = planarPoint(atOffset: offset) else { return nil }
        let distance = min(max(offset, 0), length)
        guard var before = planarPoint(atOffset: max(0, distance - 10)),
              var after = planarPoint(atOffset: min(length, distance + 10)) else { return nil }
        // A hairpin can put the two tangent endpoints at the same coordinate.
        // Prefer its outgoing direction, or the incoming one at the terminus.
        if hypot(after.x - before.x, after.y - before.y) < 0.001 {
            before = point
            after = planarPoint(atOffset: min(length, distance + 20)) ?? point
            if hypot(after.x - before.x, after.y - before.y) < 0.001 {
                before = planarPoint(atOffset: max(0, distance - 20)) ?? point
                after = point
            }
        }
        let dx = after.x - before.x
        let dy = after.y - before.y
        guard hypot(dx, dy) >= 0.001 else { return nil }
        let coordinate = CLLocationCoordinate2D(
            latitude: originLat + point.y / metersPerDegreeLat,
            longitude: originLon + point.x / metersPerDegreeLon
        )
        guard CLLocationCoordinate2DIsValid(coordinate) else { return nil }
        let degrees = atan2(dx, dy) * 180 / .pi
        return Sample(coordinate: coordinate,
                      bearing: (degrees + 360).truncatingRemainder(dividingBy: 360))
    }

    private func planarPoint(atOffset offset: CLLocationDistance) -> (x: Double, y: Double)? {
        guard offset.isFinite, xs.count >= 2, ys.count == xs.count,
              cumulative.count == xs.count, let length = cumulative.last,
              length.isFinite, length > 0 else { return nil }
        let distance = min(max(offset, 0), length)
        if distance >= length { return (xs[xs.count - 1], ys[ys.count - 1]) }

        // First cumulative distance strictly greater than the requested one.
        // Upper-bound search also skips repeated, zero-length vertices.
        var lower = 1
        var upper = cumulative.count - 1
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if cumulative[middle] <= distance { lower = middle + 1 }
            else { upper = middle }
        }
        let start = lower - 1
        let span = cumulative[lower] - cumulative[start]
        guard span > 0 else { return nil }
        let fraction = (distance - cumulative[start]) / span
        return (xs[start] + (xs[lower] - xs[start]) * fraction,
                ys[start] + (ys[lower] - ys[start]) * fraction)
    }

    /// Projette le bus sur le tracé et emballe le résultat pour les vues.
    ///
    /// Si le match contraint échoue mais qu'un match libre retomberait **avant**
    /// un arrêt déjà longé (A2 Grégoire → Bateliers), on fige l'abscisse
    /// attendue. On ne fige pas systématiquement : un avanceur faux sur un
    /// cul-de-sac (A1 Seuris → Marie Bray) doit pouvoir se corriger dès que le
    /// GPS recolle à l'aller.
    func fix(for coord: CLLocationCoordinate2D, expected: Expectation?) -> TripShapeFix? {
        if let match = match(coord, expected: expected) {
            return TripShapeFix(
                matcher: self, offset: match.offset, lateral: match.lateral, isHeld: false
            )
        }
        guard let expected else { return nil }
        if let free = match(coord, expected: nil) {
            if let floor = expected.backwardFloor, free.offset < floor {
                return TripShapeFix(
                    matcher: self,
                    offset: expected.offset,
                    lateral: Self.maxLateralMetersWithExpectation,
                    isHeld: true
                )
            }
            return TripShapeFix(
                matcher: self, offset: free.offset, lateral: free.lateral, isHeld: false
            )
        }
        return TripShapeFix(
            matcher: self,
            offset: expected.offset,
            lateral: Self.maxLateralMetersWithExpectation,
            isHeld: true
        )
    }

    /// Attente bâtie sur la dernière position mémorisée du bus, commune à la
    /// fiche horaires et à la carte pour qu'elles ne divergent jamais.
    /// Tracé unique entre le premier et le dernier arrêt indexés, dans le sens de la course.
    var pathBetweenStops: [CLLocationCoordinate2D] {
        let known = stopOffsets.compactMap { $0 }
        guard let start = known.first, let end = known.last, end > start + 1 else { return [] }
        return coordinates(from: start, to: end)
    }

    func coordinates(from startOffset: CLLocationDistance, to endOffset: CLLocationDistance) -> [CLLocationCoordinate2D] {
        let lo = min(startOffset, endOffset)
        let hi = max(startOffset, endOffset)
        guard xs.count >= 2, cumulative.count == xs.count else { return [] }

        func coord(at index: Int) -> CLLocationCoordinate2D {
            CLLocationCoordinate2D(
                latitude: originLat + ys[index] / metersPerDegreeLat,
                longitude: originLon + xs[index] / metersPerDegreeLon
            )
        }

        func coord(atOffset offset: Double) -> CLLocationCoordinate2D {
            let last = cumulative.last ?? 0
            let clamped = min(max(offset, 0), last)
            if clamped <= 0 { return coord(at: 0) }
            for i in 1..<cumulative.count {
                if cumulative[i] >= clamped {
                    let span = cumulative[i] - cumulative[i - 1]
                    let t = span > 0 ? (clamped - cumulative[i - 1]) / span : 0
                    let x = xs[i - 1] + (xs[i] - xs[i - 1]) * t
                    let y = ys[i - 1] + (ys[i] - ys[i - 1]) * t
                    return CLLocationCoordinate2D(
                        latitude: originLat + y / metersPerDegreeLat,
                        longitude: originLon + x / metersPerDegreeLon
                    )
                }
            }
            return coord(at: xs.count - 1)
        }

        var result: [CLLocationCoordinate2D] = [coord(atOffset: lo)]
        if xs.count > 2 {
            for i in 1..<(cumulative.count - 1) where cumulative[i] > lo && cumulative[i] < hi {
                result.append(coord(at: i))
            }
        }
        result.append(coord(atOffset: hi))
        return result
    }

    func expectation(
        vehicleKey: String,
        tripId: String,
        now: Date = Date()
    ) -> Expectation? {
        guard let entry = TripShapeProgressStore.entry(vehicleKey: vehicleKey, tripId: tripId) else {
            return nil
        }
        // Le bus a roulé depuis : la tolérance vers l'avant suit le temps écoulé
        // (~15 m/s), sinon un retour après plusieurs minutes d'absence
        // ramènerait l'icône en arrière.
        let age = max(0, now.timeIntervalSince(entry.updatedAt))
        let reachedTerminus = (lastStopOffset ?? .greatestFiniteMagnitude)
            <= entry.offset + Self.passedMarginMeters
        // Plancher dur = arrêts longés seuls. Y coller aussi « dernière
        // abscisse − 30 m » empêchait de rester sur l'aller d'un cul-de-sac
        // (A1 Seuris) : dès l'approche du poteau, seul le retour (mêmes
        // coords, abscisse plus haute) restait admissible.
        return Expectation(
            offset: entry.offset,
            forwardSlack: min(6_000, 400 + age * 15),
            // Vers l'arrière, seul le bruit GPS est toléré sans pénalité : au
            // poteau, deux positions consécutives varient d'une dizaine de
            // mètres, jamais d'une centaine.
            backwardSlack: reachedTerminus ? 120 : 30,
            backwardFloor: entry.servedStopFloor,
            isTerminal: reachedTerminus
        )
    }
}

/// Dernière abscisse connue d'un bus sur sa course.
///
/// Le map-matching a besoin d'une position attendue pour trancher entre deux
/// projections (rue empruntée à l'aller et au retour). Gardée dans le view
/// model, elle disparaissait dès que l'utilisateur quittait la fiche ligne et le
/// bus pouvait alors être replacé au mauvais passage. Ce store vit au niveau du
/// process, comme `VehicleLastMovedStore`.
enum TripShapeProgressStore {
    struct Entry {
        let offset: CLLocationDistance
        /// Abscisse du dernier arrêt longé par le bus sur cette course, majorée
        /// de la marge de franchissement. Ne redescend jamais.
        let servedStopFloor: CLLocationDistance?
        let updatedAt: Date
    }

    /// Au-delà, l'entrée ne dit plus rien d'utile (bus garé, course suivante).
    private static let maxAge: TimeInterval = 30 * 60
    private static let maxEntries = 200
    private static let lock = NSLock()
    private static var entries: [String: Entry] = [:]

    static func entry(vehicleKey: String, tripId: String) -> Entry? {
        let key = "\(vehicleKey)|\(tripId)"
        lock.lock()
        defer { lock.unlock() }
        guard let entry = entries[key] else { return nil }
        guard Date().timeIntervalSince(entry.updatedAt) <= maxAge else {
            entries.removeValue(forKey: key)
            return nil
        }
        return entry
    }

    /// - Parameter servedStopFloor: plancher armé par la position courante
    ///   (`TripShapeMatcher.servedStopFloor(atOffset:)`), conservé au maximum de
    ///   ce qui a déjà été atteint : le bus longe un arrêt puis s'en éloigne, le
    ///   plancher doit rester une fois l'arrêt derrière lui.
    /// - Parameter allowFloorRetreat: correction autorisée (ex. horaire qui
    ///   désavoue une avance fausse sur cul-de-sac) — le plancher peut
    ///   redescendre avec la nouvelle abscisse.
    static func remember(
        offset: CLLocationDistance,
        servedStopFloor: CLLocationDistance?,
        vehicleKey: String,
        tripId: String,
        allowFloorRetreat: Bool = false
    ) {
        let key = "\(vehicleKey)|\(tripId)"
        let now = Date()
        lock.lock()
        defer { lock.unlock() }
        let previous = entries[key]
        let floor: CLLocationDistance?
        if allowFloorRetreat {
            floor = servedStopFloor
        } else {
            floor = [servedStopFloor, previous?.servedStopFloor]
                .compactMap { $0 }
                .max()
        }
        entries[key] = Entry(offset: offset, servedStopFloor: floor, updatedAt: now)
        guard entries.count > maxEntries else { return }
        entries = entries.filter { now.timeIntervalSince($0.value.updatedAt) <= maxAge }
    }

    static func forget(vehicleKey: String, tripId: String) {
        lock.lock()
        defer { lock.unlock() }
        entries.removeValue(forKey: "\(vehicleKey)|\(tripId)")
    }
}
