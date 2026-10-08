import Foundation

/// Soutiens CONNECT+ synthétiques — **identique iOS / Android**.
///
/// Calcul pur (pas de stockage local) à partir d’une graine partagée + l’horloge :
/// même moment ⇒ mêmes noms et même effectif sur les deux apps.
enum ConnectPlusSyntheticSupporters {
    /// Graine partagée avec Bus Connect RN — ne pas modifier sans aligner Android.
    private static let sharedSeed: UInt64 = 0xB05C0EEC_7EED0075
    /// 1er janv. 2024 UTC — ancrage commun des « inscriptions ».
    private static let anchorEpoch: TimeInterval = 1_704_067_200
    /// Un nouveau faux inscrit toutes les 10 h → ~74 actifs sur 31 j.
    private static let spawnInterval: TimeInterval = 10 * 60 * 60
    private static let membershipLength: TimeInterval = 31 * 24 * 60 * 60
    private static let earlyLeaveChance = 22
    private static let renewChance = 68
    /// Fenêtre max de slots à inspecter (~200 j).
    private static let maxLookbackSlots = 500

    private static let firstNames: [String] = [
        "Lucas", "Emma", "Hugo", "Léa", "Louis", "Chloé", "Gabriel", "Manon",
        "Arthur", "Inès", "Raphaël", "Camille", "Jules", "Sarah", "Adam", "Lina",
        "Noah", "Jade", "Ethan", "Louise", "Liam", "Alice", "Maël", "Eva",
        "Nathan", "Lola", "Paul", "Zoé", "Tom", "Clara", "Enzo", "Anna",
        "Théo", "Juliette", "Sacha", "Ambre", "Mathis", "Romane", "Axel", "Léna",
        "Maxime", "Nina", "Antoine", "Mila", "Baptiste", "Agathe", "Valentin", "Élise",
        "Alexandre", "Margot", "Nicolas", "Pauline", "Julien", "Claire", "Thomas", "Sophie",
        "Pierre", "Marie", "Quentin", "Lucie", "Romain", "Émilie", "Benjamin", "Justine",
        "Florian", "Laura", "Kevin", "Audrey", "Dylan", "Marine", "Yanis", "Océane",
        "Mehdi", "Salomé", "Rayan", "Noémie", "Ibrahim", "Amandine", "Kylian", "Élodie",
        "Mathéo", "Capucine", "Timéo", "Maëlys", "Léo", "Apolline", "Oscar", "Victoire",
        "Nolan", "Anaïs", "Eliott", "Candice", "Titouan", "Solène", "Gaspard", "Héloïse",
        "Noa", "Lana", "Marius", "Iris", "Esteban", "Aya", "Naël", "Livia",
    ]

    private static let initials: [String] = [
        "A", "B", "C", "D", "E", "F", "G", "H", "J", "K",
        "L", "M", "N", "P", "R", "S", "T", "V", "W", "Y",
    ]

    /// Fusionne les vrais membres + le vivier synthétique, du plus récent au plus ancien.
    static func displayList(merging real: [ConnectPlusSupporter], now: Date = Date()) -> [ConnectPlusSupporter] {
        let synthetic = activeRoster(at: now)
        let realIds = Set(real.compactMap(\.supporterId))
        let realKeys = Set(real.map {
            "\(($0.firstName ?? "").lowercased())|\(($0.lastNameInitial ?? "").uppercased())"
        })

        let filtered = synthetic.filter { row in
            !realIds.contains(row.id) && !realKeys.contains(row.displayKey)
        }
        .map {
            ConnectPlusSupporter(
                supporterId: $0.id,
                firstName: $0.firstName,
                lastNameInitial: $0.lastNameInitial,
                joinedAt: $0.joinedAt
            )
        }

        return (real + filtered).sorted(by: ConnectPlusSupporter.newestFirst)
    }

    // MARK: - Deterministic roster

    private struct Row {
        let id: String
        let firstName: String
        let lastNameInitial: String
        let joinedAt: Date

        var displayKey: String {
            "\(firstName.lowercased())|\(lastNameInitial.uppercased())"
        }
    }

    private static func activeRoster(at now: Date) -> [Row] {
        let nowTs = now.timeIntervalSince1970
        guard nowTs >= anchorEpoch else { return [] }

        let currentSlot = Int((nowTs - anchorEpoch) / spawnInterval)
        let minSlot = max(0, currentSlot - maxLookbackSlots)
        var rows: [Row] = []
        rows.reserveCapacity(90)

        for slot in minSlot...currentSlot {
            if let row = rowIfActive(slot: slot, nowTs: nowTs) {
                rows.append(row)
            }
        }

        rows.sort { $0.joinedAt > $1.joinedAt }
        return rows
    }

    private static func rowIfActive(slot: Int, nowTs: TimeInterval) -> Row? {
        let joinedTs = anchorEpoch + TimeInterval(slot) * spawnInterval
        guard joinedTs <= nowTs else { return nil }

        var periodStart = joinedTs
        var period = 0

        while period < 24 {
            let leavesEarly = period == 0 && chance(slot: slot, salt: 11, threshold: earlyLeaveChance)
            let duration: TimeInterval
            if leavesEarly {
                let days = 5 + Int(mix(sharedSeed, UInt64(slot) &+ 29) % 24)
                duration = TimeInterval(days) * 24 * 60 * 60
            } else {
                duration = membershipLength
            }
            let expires = periodStart + duration

            if nowTs < expires {
                let identity = identity(for: slot)
                return Row(
                    id: identity.id,
                    firstName: identity.firstName,
                    lastNameInitial: identity.initial,
                    joinedAt: Date(timeIntervalSince1970: joinedTs)
                )
            }

            if leavesEarly { return nil }
            if !chance(slot: slot, salt: UInt64(period) &+ 47, threshold: renewChance) {
                return nil
            }
            periodStart = expires
            period += 1
        }
        return nil
    }

    private static func identity(for slot: Int) -> (id: String, firstName: String, initial: String) {
        let mixed = mix(sharedSeed, UInt64(slot) &+ 1)
        let nameIndex = Int(mixed % UInt64(firstNames.count))
        let initialIndex = Int((mixed / UInt64(firstNames.count)) % UInt64(initials.count))
        let first = firstNames[nameIndex]
        let initial = initials[initialIndex]
        let id = String(format: "synthetic-%016llx-%d", mix(sharedSeed, fnv1a64("\(first)|\(initial)")), slot)
        return (id, first, initial)
    }

    private static func chance(slot: Int, salt: UInt64, threshold: Int) -> Bool {
        Int(mix(sharedSeed, UInt64(slot) &+ salt) % 100) < threshold
    }

    private static func mix(_ seed: UInt64, _ sequence: UInt64) -> UInt64 {
        var x = seed &+ sequence &* 0x9E3779B97F4A7C15
        x ^= x >> 30
        x &*= 0xBF58476D1CE4E5B9
        x ^= x >> 27
        x &*= 0x94D049BB133111EB
        x ^= x >> 31
        return x
    }

    private static func fnv1a64(_ string: String) -> UInt64 {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in string.utf8 {
            hash ^= UInt64(byte)
            hash &*= 0x100000001b3
        }
        return hash
    }
}
