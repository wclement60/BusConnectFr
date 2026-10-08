import Foundation

/// Reconnaît les favoris historiques et réconcilie une tentative dont la
/// réponse a pu être perdue, sans écraser une modification faite ailleurs.
@MainActor
enum FavoriteTripCreationPersistence {
    enum Decision {
        case alreadySaved
        case insert
        case replace(FavoriteTrip)
    }

    enum Error: LocalizedError {
        case ambiguousExisting
        case changedElsewhere

        var errorDescription: String? {
            switch self {
            case .ambiguousExisting:
                return "Un favori existe déjà pour cette course, mais son identité ne peut pas être vérifiée. Fermez ce formulaire et gérez ce trajet depuis Mes trajets."
            case .changedElsewhere:
                return "Ce favori a été modifié ou retiré ailleurs. Fermez ce formulaire puis sélectionnez à nouveau votre départ pour retrouver les derniers réglages, sans écraser les changements d’un autre appareil."
            }
        }
    }

    static func findExisting(
        userId: String,
        networkId: String,
        routeId: String,
        details: FavoriteTripCreationDetails
    ) async throws -> FavoriteTrip? {
        try await findExisting(
            userId: userId, networkId: networkId, routeId: routeId, details: details,
            lookup: { userId, networkId, tripId in
                try await SupabaseService.shared.fetchFavoriteTripForTrip(
                    userId: userId, networkId: networkId, tripId: tripId
                )
            }
        )
    }

    /// La lecture canonique conserve le comportement historique : le dernier
    /// segment enregistré pour la course. L'alias numérique n'est accepté que
    /// pour le VJourney fourni par la résolution exacte de cette course.
    static func findExisting(
        userId: String,
        networkId: String,
        routeId: String,
        details: FavoriteTripCreationDetails,
        lookup: (String, String, String) async throws -> FavoriteTrip?
    ) async throws -> FavoriteTrip? {
        func validate(_ trip: FavoriteTrip?, expectedTripId: String) throws -> FavoriteTrip? {
            guard let trip else { return nil }
            // Une ligne inconnue ne prouve pas qu'il s'agit de la même course.
            // La considérer absente permettrait de créer un deuxième favori.
            guard trip.networkId == networkId, trip.routeId == routeId,
                  trip.tripId == expectedTripId else { throw Error.ambiguousExisting }
            return trip
        }

        let canonical = try validate(
            await lookup(userId, networkId, details.tripId), expectedTripId: details.tripId
        )
        guard let journeyId = details.citywayVjourneyId,
              String(journeyId) != details.tripId else { return canonical }
        let aliasId = String(journeyId)
        let historical = try validate(
            await lookup(userId, networkId, aliasId), expectedTripId: aliasId
        )
        guard canonical == nil || historical == nil else { throw Error.ambiguousExisting }
        return canonical ?? historical
    }

    /// À appeler après une nouvelle lecture, juste avant chaque tentative.
    /// `createdAt` ne décrit pas les réglages ; NULL et les valeurs explicites
    /// équivalentes des anciennes préférences sont donc comparés sémantiquement.
    static func decision(
        original: FavoriteTrip?, latest: FavoriteTrip?, desired: FavoriteTrip
    ) throws -> Decision {
        if let latest, equivalent(latest, desired) { return .alreadySaved }
        guard let original else {
            guard latest == nil else { throw Error.changedElsewhere }
            return .insert
        }
        guard let latest, equivalent(original, latest),
              desired.networkId == original.networkId,
              desired.tripId == original.tripId else { throw Error.changedElsewhere }
        return .replace(latest)
    }

    private static func equivalent(_ lhs: FavoriteTrip, _ rhs: FavoriteTrip) -> Bool {
        state(lhs) == state(rhs)
    }

    private static func state(_ trip: FavoriteTrip) -> FavoriteTrip {
        let preferences = trip.effectiveAlertPreferences
        return FavoriteTrip(
            networkId: trip.networkId, tripId: trip.tripId, routeId: trip.routeId,
            routeShortName: trip.routeShortName, routeColor: trip.routeColor,
            routeTextColor: trip.routeTextColor, tripHeadsign: trip.tripHeadsign,
            departureStopId: trip.departureStopId, departureStopName: trip.departureStopName,
            arrivalStopId: trip.arrivalStopId, arrivalStopName: trip.arrivalStopName,
            directionId: trip.directionId, citywayVjourneyId: trip.citywayVjourneyId,
            scheduledDepartureTime: trip.scheduledDepartureTime,
            scheduledArrivalTime: trip.scheduledArrivalTime, createdAt: nil,
            alertPreferences: FavoriteTripAlertPreferences(
                weekdays: preferences.weekdays, approaching: preferences.approaching,
                liveStarted: preferences.liveStarted, delay: preferences.delay,
                cancellation: preferences.cancellation, leadMinutes: preferences.leadMinutes,
                stopsBefore: preferences.stopsBefore
            )
        )
    }
}
