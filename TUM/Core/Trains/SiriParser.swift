import Foundation

/// Parse le flux SIRI Lite "Estimated Timetable" (XML) pour en extraire, par train
/// et par gare : la voie/quai, le statut (retard/suppression) et le retard en secondes.
/// Port de getPlatformData() (src/services/realtimeService.js), via XMLParser (SAX).
final class SiriEstimatedTimetableParser: NSObject, XMLParserDelegate {

    typealias StopInfo = TrainRealtimeSnapshot.SiriStopInfo
    typealias StationEntry = TrainRealtimeSnapshot.SiriStationEntry

    private struct CallBuf {
        var stopName: String?
        var depPlatform: String?
        var arrPlatform: String?
        var depStatus: String?
        var arrStatus: String?
        var aimedDep: String?
        var expectedDep: String?
        var cancelled = false
    }

    private var byTrain: [String: [String: StopInfo]] = [:]
    private var byStation: [String: [StationEntry]] = [:]

    // Etat courant
    private var trainNumber: String?
    private var journeyCancelled = false
    private var calls: [CallBuf] = []
    private var currentCall: CallBuf?
    private var text = ""

    func parse(_ data: Data) -> (byTrain: [String: [String: StopInfo]], byStation: [String: [StationEntry]]) {
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.delegate = self
        parser.parse()
        return (byTrain, byStation)
    }

    // MARK: XMLParserDelegate

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String]) {
        text = ""
        switch elementName {
        case "EstimatedVehicleJourney":
            trainNumber = nil
            journeyCancelled = false
            calls = []
        case "RecordedCall", "EstimatedCall":
            currentCall = CallBuf()
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        text += string
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch elementName {
        case "TrainNumberRef":
            if trainNumber == nil, !value.isEmpty { trainNumber = value }
        case "StopPointName":
            currentCall?.stopName = value
        case "DeparturePlatformName":
            currentCall?.depPlatform = value.isEmpty ? nil : value
        case "ArrivalPlatformName":
            currentCall?.arrPlatform = value.isEmpty ? nil : value
        case "DepartureStatus":
            currentCall?.depStatus = value.isEmpty ? nil : value
        case "ArrivalStatus":
            currentCall?.arrStatus = value.isEmpty ? nil : value
        case "AimedDepartureTime":
            currentCall?.aimedDep = value
        case "ExpectedDepartureTime":
            currentCall?.expectedDep = value
        case "Cancellation":
            if value.lowercased() == "true" {
                if currentCall != nil { currentCall?.cancelled = true } else { journeyCancelled = true }
            }
        case "RecordedCall", "EstimatedCall":
            if let call = currentCall { calls.append(call) }
            currentCall = nil
        case "EstimatedVehicleJourney":
            finalizeJourney()
        default:
            break
        }
    }

    // MARK: Finalisation

    private func finalizeJourney() {
        guard let tn = trainNumber else { calls = []; return }

        for call in calls {
            guard let rawName = call.stopName, !rawName.isEmpty else { continue }
            let cancelled = journeyCancelled || call.cancelled

            let depDelaySec = delaySeconds(aimed: call.aimedDep, expected: call.expectedDep)
            let hasImplicitDelay = depDelaySec != nil && depDelaySec != 0
            if call.depPlatform == nil && call.arrPlatform == nil && call.depStatus == nil
                && call.arrStatus == nil && !hasImplicitDelay && !cancelled { continue }

            let effectiveDepStatus = cancelled ? "cancelled"
                : (call.depStatus ?? ((hasImplicitDelay && (depDelaySec ?? 0) > 0) ? "delayed" : nil))
            let effectiveArrStatus = cancelled ? "cancelled" : call.arrStatus

            let norm = TrainRealtimeSupport.normalizeSIRI(rawName)
            let info = StopInfo(depPlatform: call.depPlatform,
                                arrPlatform: call.arrPlatform,
                                depStatus: effectiveDepStatus,
                                arrStatus: effectiveArrStatus,
                                depDelaySec: depDelaySec)
            byTrain[tn, default: [:]][norm] = info

            let depHHMM = hhmm(call.aimedDep) ?? hhmm(call.expectedDep)
            let entry = StationEntry(trainNum: tn,
                                     depTime: depHHMM,
                                     platform: call.depPlatform ?? call.arrPlatform,
                                     depStatus: effectiveDepStatus,
                                     arrStatus: effectiveArrStatus,
                                     depDelaySec: depDelaySec)
            byStation[norm, default: []].append(entry)

            // Indexer aussi le nom de base avant " - ".
            if let range = rawName.range(of: " - ") {
                let baseNorm = TrainRealtimeSupport.normalizeSIRI(String(rawName[..<range.lowerBound]))
                if baseNorm != norm {
                    byTrain[tn, default: [:]][baseNorm] = info
                    byStation[baseNorm, default: []].append(entry)
                }
            }
        }
        calls = []
    }

    private func delaySeconds(aimed: String?, expected: String?) -> Int? {
        guard let aimed, let expected,
              let a = Self.iso.date(from: aimed) ?? Self.isoNoFraction.date(from: aimed),
              let e = Self.iso.date(from: expected) ?? Self.isoNoFraction.date(from: expected)
        else { return nil }
        return Int(e.timeIntervalSince(a).rounded())
    }

    private func hhmm(_ iso: String?) -> String? {
        guard let iso else { return nil }
        // Extrait "T HH:MM" sans dependre du fuseau.
        guard let tRange = iso.range(of: "T") else { return nil }
        let after = iso[tRange.upperBound...]
        let comps = after.split(separator: ":")
        guard comps.count >= 2 else { return nil }
        let h = String(comps[0])
        let m = String(comps[1].prefix(2))
        return "\(h):\(m)"
    }

    private static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let isoNoFraction: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()
}
