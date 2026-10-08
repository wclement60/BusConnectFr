import Foundation
import CoreLocation
import MapKit

/// Reconstruction du tracé (VehicleTripDetails.js) : shape GTFS en priorité, MKDirections en repli.
enum AdminTripRouteBuilder {
    private static let gapSeconds: TimeInterval = 15 * 60
    private static let maxGapDistanceM = 2000.0
    private static let maxConnectDistanceM = 5000.0
    private static let onShapeThresholdM = 80.0
    private static let shapeDetourRatio = 3.0
    private static let shapeDetourMinExtraM = 300.0
    private static let shortGapFallbackM = 1000.0

    private struct TimedPoint {
        let coordinate: CLLocationCoordinate2D
        let timestamp: Date?
    }

    private struct LonLat {
        var lon: Double
        var lat: Double

        init(lon: Double, lat: Double) {
            self.lon = lon
            self.lat = lat
        }

        init(_ coordinate: CLLocationCoordinate2D) {
            lon = coordinate.longitude
            lat = coordinate.latitude
        }

        var coordinate: CLLocationCoordinate2D {
            CLLocationCoordinate2D(latitude: lat, longitude: lon)
        }
    }

    private struct Projection {
        let index: Int
        let t: Double
        let point: LonLat
        let dist: Double
    }

    static func buildMatchedSegments(
        pathPoints: [AdminTripPathPoint],
        shape: [CLLocationCoordinate2D]
    ) async -> [[CLLocationCoordinate2D]] {
        let timed = pathPoints.map { TimedPoint(coordinate: $0.coordinate, timestamp: $0.timestamp) }
        let segments = buildPathSegments(timed)
        guard !segments.isEmpty else { return [] }

        let shapeCoords = shape.count >= 2 ? shape.map { LonLat($0) } : nil
        var result: [[CLLocationCoordinate2D]] = []

        for segment in segments {
            let built = await buildSegment(segment, shapeCoords: shapeCoords)
            for part in built where part.count >= 2 {
                result.append(part)
            }
        }

        return result
    }

    private static func buildPathSegments(_ points: [TimedPoint]) -> [[TimedPoint]] {
        guard points.count >= 2 else { return points.isEmpty ? [] : [points] }

        let sorted = points.sorted {
            ($0.timestamp ?? .distantPast) < ($1.timestamp ?? .distantPast)
        }

        var segments: [[TimedPoint]] = []
        var current = [sorted[0]]

        for i in 1..<sorted.count {
            let prev = sorted[i - 1]
            let curr = sorted[i]
            let gapSec: TimeInterval = {
                guard let a = prev.timestamp, let b = curr.timestamp else { return 0 }
                return b.timeIntervalSince(a)
            }()
            let distM = haversineM(prev.coordinate, curr.coordinate)
            let tooFar = distM > maxConnectDistanceM
            let longGap = gapSec > gapSeconds && distM > maxGapDistanceM

            if (tooFar || longGap) && current.count >= 2 {
                segments.append(current)
                current = [curr]
            } else {
                current.append(curr)
            }
        }

        if current.count >= 2 { segments.append(current) }
        return segments
    }

    private static func buildSegment(
        _ segment: [TimedPoint],
        shapeCoords: [LonLat]?
    ) async -> [[CLLocationCoordinate2D]] {
        guard segment.count >= 2 else { return [] }

        guard let shapeCoords, shapeCoords.count >= 2 else {
            if let matched = await matchSegmentWithDirections(segment) {
                return [matched]
            }
            return [segment.map(\.coordinate)]
        }

        var result: [[CLLocationCoordinate2D]] = []
        let projections = segment.map { projectOnPolyline(LonLat($0.coordinate), shapeCoords) }

        var coords: [LonLat] = [
            projections[0].dist < onShapeThresholdM
                ? projections[0].point
                : LonLat(segment[0].coordinate)
        ]

        func flush() {
            if coords.count >= 2 { result.append(coords.map(\.coordinate)) }
            coords = []
        }

        for i in 1..<segment.count {
            let prevProj = projections[i - 1]
            let currProj = projections[i]
            let prevOn = prevProj.dist < onShapeThresholdM
            let currOn = currProj.dist < onShapeThresholdM

            let section = extractShapeSection(shapeCoords, from: prevProj, to: currProj)
            let sectionLen = polylineLength(section)
            let directDist = haversineM(segment[i - 1].coordinate, segment[i].coordinate)

            let isDetour = sectionLen > directDist * shapeDetourRatio
                && sectionLen - directDist > shapeDetourMinExtraM
            let isCollapsed = directDist > 120 && sectionLen < directDist * 0.5
            let shapeIntermediate = max(0, section.count - 2)
            let hasEnoughShape = shapeIntermediate >= max(1, Int(floor(sectionLen / 80)))
            let shapeReliable = prevOn && currOn && !isDetour && !isCollapsed && hasEnoughShape

            if shapeReliable {
                if coords.isEmpty { coords.append(prevProj.point) }
                coords.append(contentsOf: section.dropFirst())
                continue
            }

            if let directions = await directionsBetween(segment[i - 1].coordinate, segment[i].coordinate) {
                if coords.isEmpty, let first = directions.first { coords.append(LonLat(first)) }
                coords.append(contentsOf: directions.dropFirst().map { LonLat($0) })
                continue
            }

            if shapeIntermediate >= 1 && !isCollapsed {
                if coords.isEmpty { coords.append(prevProj.point) }
                coords.append(contentsOf: section.dropFirst())
                continue
            }

            if directDist <= shortGapFallbackM {
                let target = currOn ? currProj.point : LonLat(segment[i].coordinate)
                if coords.isEmpty {
                    coords.append(prevOn ? prevProj.point : LonLat(segment[i - 1].coordinate))
                }
                coords.append(target)
                continue
            }

            flush()
            coords = [currOn ? currProj.point : LonLat(segment[i].coordinate)]
        }

        flush()
        return result
    }

    private static func matchSegmentWithDirections(_ segment: [TimedPoint]) async -> [CLLocationCoordinate2D]? {
        var merged: [CLLocationCoordinate2D] = []
        for i in 1..<segment.count {
            if let part = await directionsBetween(segment[i - 1].coordinate, segment[i].coordinate) {
                if merged.isEmpty {
                    merged.append(contentsOf: part)
                } else {
                    merged.append(contentsOf: part.dropFirst())
                }
            } else if merged.isEmpty {
                merged = [segment[i - 1].coordinate, segment[i].coordinate]
            } else {
                merged.append(segment[i].coordinate)
            }
        }
        return merged.count >= 2 ? merged : nil
    }

    private static func directionsBetween(
        _ from: CLLocationCoordinate2D,
        _ to: CLLocationCoordinate2D
    ) async -> [CLLocationCoordinate2D]? {
        guard CLLocationCoordinate2DIsValid(from), CLLocationCoordinate2DIsValid(to) else { return nil }
        if haversineM(from, to) < 5 { return [from, to] }

        let request = MKDirections.Request()
        request.source = MKMapItem(placemark: MKPlacemark(coordinate: from))
        request.destination = MKMapItem(placemark: MKPlacemark(coordinate: to))
        request.transportType = .automobile

        do {
            let response = try await MKDirections(request: request).calculate()
            guard let polyline = response.routes.first?.polyline else { return nil }
            var coords = [CLLocationCoordinate2D](repeating: kCLLocationCoordinate2DInvalid, count: polyline.pointCount)
            polyline.getCoordinates(&coords, range: NSRange(location: 0, length: polyline.pointCount))
            return coords.count >= 2 ? coords : nil
        } catch {
            return nil
        }
    }

    private static func extractShapeSection(
        _ polyline: [LonLat],
        from: Projection,
        to: Projection
    ) -> [LonLat] {
        var f = from
        var t = to
        if f.index > t.index || (f.index == t.index && f.t > t.t) {
            swap(&f, &t)
        }

        var coords = [f.point]
        if f.index == t.index {
            if f.t < t.t { coords.append(t.point) }
            return coords
        }

        let startNext = f.index + 1
        if startNext <= t.index {
            coords.append(contentsOf: polyline[startNext...t.index])
        }
        coords.append(t.point)
        return coords
    }

    private static func projectOnPolyline(_ point: LonLat, _ polyline: [LonLat]) -> Projection {
        var best = Projection(index: 0, t: 0, point: polyline[0], dist: .infinity)
        guard polyline.count >= 2 else { return best }

        for i in 0..<(polyline.count - 1) {
            let res = projectOnSegment(point, polyline[i], polyline[i + 1])
            if res.dist < best.dist {
                best = Projection(index: i, t: res.t, point: res.point, dist: res.dist)
            }
        }
        return best
    }

    private static func projectOnSegment(
        _ p: LonLat,
        _ a: LonLat,
        _ b: LonLat
    ) -> (t: Double, point: LonLat, dist: Double) {
        let abx = b.lon - a.lon
        let aby = b.lat - a.lat
        let apx = p.lon - a.lon
        let apy = p.lat - a.lat
        let ab2 = abx * abx + aby * aby
        var t = ab2 == 0 ? 0 : (apx * abx + apy * aby) / ab2
        t = max(0, min(1, t))
        let point = LonLat(lon: a.lon + t * abx, lat: a.lat + t * aby)
        return (t, point, haversineM(p.coordinate, point.coordinate))
    }

    private static func polylineLength(_ coords: [LonLat]) -> Double {
        guard coords.count >= 2 else { return 0 }
        var total = 0.0
        for i in 1..<coords.count {
            total += haversineM(coords[i - 1].coordinate, coords[i].coordinate)
        }
        return total
    }

    private static func haversineM(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
        CLLocation(latitude: a.latitude, longitude: a.longitude)
            .distance(from: CLLocation(latitude: b.latitude, longitude: b.longitude))
    }

    // MARK: - Retard / avance aux points de passage (VehicleTripDetails.js)

    /// Décalage en minutes (+ = retard, − = avance) à une position GPS, par interpolation sur le shape GTFS.
    static func computeDelayMinutesAtPoint(
        coordinate: CLLocationCoordinate2D,
        timestamp: Date?,
        stops: [AdminTripMapStop],
        shape: [CLLocationCoordinate2D]
    ) -> Int? {
        guard let timestamp, shape.count >= 2, stops.count >= 2 else { return nil }

        let shapeCoords = shape.map { LonLat($0) }
        let point = LonLat(coordinate)

        var stopData: [(distAlong: Double, timeSec: Int)] = []
        for stop in stops {
            guard let timeSec = gtfsTimeToSeconds(stop.scheduledTime) else { continue }
            let proj = projectOnPolyline(LonLat(stop.coordinate), shapeCoords)
            stopData.append((distAlongPolyline(shapeCoords, proj), timeSec))
        }
        stopData.sort { $0.distAlong < $1.distAlong }
        guard stopData.count >= 2 else { return nil }

        let pProj = projectOnPolyline(point, shapeCoords)
        let pDist = distAlongPolyline(shapeCoords, pProj)

        var before: (distAlong: Double, timeSec: Int)?
        var after: (distAlong: Double, timeSec: Int)?
        for stop in stopData {
            if stop.distAlong <= pDist,
               before == nil || stop.distAlong > before!.distAlong {
                before = stop
            }
            if stop.distAlong >= pDist,
               after == nil || stop.distAlong < after!.distAlong {
                after = stop
            }
        }

        let theoreticalSec: Int
        if let before, let after, after.distAlong > before.distAlong {
            let frac = (pDist - before.distAlong) / (after.distAlong - before.distAlong)
            theoreticalSec = before.timeSec + Int(frac * Double(after.timeSec - before.timeSec))
        } else if let before {
            theoreticalSec = before.timeSec
        } else if let after {
            theoreticalSec = after.timeSec
        } else {
            return nil
        }

        let calendar = Calendar.current
        let comps = calendar.dateComponents([.hour, .minute, .second], from: timestamp)
        let actualSec = (comps.hour ?? 0) * 3600 + (comps.minute ?? 0) * 60 + (comps.second ?? 0)
        var diff = actualSec - theoreticalSec
        if diff > 12 * 3600 { diff -= 24 * 3600 }
        if diff < -12 * 3600 { diff += 24 * 3600 }
        return Int((Double(diff) / 60.0).rounded())
    }

    private static func distAlongPolyline(_ polyline: [LonLat], _ proj: Projection) -> Double {
        guard !polyline.isEmpty else { return 0 }
        var distance = 0.0
        if proj.index > 0 {
            for i in 0..<proj.index {
                distance += haversineM(polyline[i].coordinate, polyline[i + 1].coordinate)
            }
        }
        if proj.index < polyline.count {
            distance += haversineM(polyline[proj.index].coordinate, proj.point.coordinate)
        }
        return distance
    }

    private static func gtfsTimeToSeconds(_ hhmmss: String?) -> Int? {
        guard let hhmmss else { return nil }
        let parts = hhmmss.split(separator: ":")
        guard parts.count >= 2,
              let hours = Int(parts[0]),
              let minutes = Int(parts[1]) else { return nil }
        let seconds = parts.count >= 3 ? (Int(parts[2]) ?? 0) : 0
        return hours * 3600 + minutes * 60 + seconds
    }
}
