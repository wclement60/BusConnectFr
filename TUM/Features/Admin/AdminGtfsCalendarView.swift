import SwiftUI

// MARK: - Modèles & logique (GTFSExpirationCalendar.js)

enum GtfsExpirationStatus: String, CaseIterable {
    case expired
    case critical
    case warning
    case ok
    case unknown
    case error

    var label: String {
        switch self {
        case .expired: return "Expiré"
        case .critical: return "Critique (≤ 7 j)"
        case .warning: return "Attention (≤ 30 j)"
        case .ok: return "À jour"
        case .unknown: return "Données manquantes"
        case .error: return "Erreur"
        }
    }

    var color: Color {
        switch self {
        case .expired: return .red
        case .critical: return .orange
        case .warning: return .yellow
        case .ok: return .green
        case .unknown, .error: return .gray
        }
    }

    var icon: String {
        switch self {
        case .expired, .critical: return "exclamationmark.triangle.fill"
        case .warning, .unknown, .error: return "info.circle.fill"
        case .ok: return "checkmark.circle.fill"
        }
    }

    var sortPriority: Int {
        switch self {
        case .expired: return 0
        case .critical: return 1
        case .warning: return 2
        case .ok: return 3
        case .unknown: return 4
        case .error: return 5
        }
    }
}

enum GTFSDateParser {
    static func parse(_ raw: String?) -> Date? {
        guard let raw, !raw.isEmpty else { return nil }

        if raw.contains("-") {
            let parts = raw.split(separator: "-").compactMap { Int($0) }
            guard parts.count == 3 else { return nil }
            return Calendar.current.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
        }

        let digits = raw.filter(\.isNumber)
        guard digits.count == 8,
              let year = Int(digits.prefix(4)),
              let month = Int(digits.dropFirst(4).prefix(2)),
              let day = Int(digits.suffix(2)) else { return nil }

        return Calendar.current.date(from: DateComponents(year: year, month: month, day: day))
    }

    static func formatted(_ date: Date?) -> String {
        guard let date else { return "Non disponible" }
        return date.formatted(.dateTime.day().month(.wide).year())
    }

    static func isSameDay(_ lhs: Date?, _ rhs: Date) -> Bool {
        guard let lhs else { return false }
        return Calendar.current.isDate(lhs, inSameDayAs: rhs)
    }
}

struct GtfsNetworkExpiration: Identifiable, Hashable {
    let id: String
    let networkId: String
    let agencyName: String
    let agencyId: String
    let expirationDate: String?
    let parsedExpirationDate: Date?
    let daysUntilExpiration: Int?
    let status: GtfsExpirationStatus
    let calendarEndDate: String?
    let latestExceptionDate: String?

    var daysLabel: String? {
        guard let days = daysUntilExpiration else { return nil }
        if days < 0 {
            return "Expiré depuis \(abs(days)) jour(s)"
        }
        return "\(days) jour(s) restant(s)"
    }
}

struct GtfsCalendarDay: Identifiable {
    let id = UUID()
    let date: Date
    let isCurrentMonth: Bool
    let isToday: Bool
    let networks: [GtfsNetworkExpiration]

    var hasExpiration: Bool { !networks.isEmpty }
}

// MARK: - Service Supabase

private enum GtfsCalendarService {
    struct CalendarEndRow: Decodable { let endDate: String }
    struct CalendarExceptionRow: Decodable { let date: String }

    static func fetchNetworkExpirations() async throws -> [GtfsNetworkExpiration] {
        let published = Config.gtfsServiceURL == nil ? nil : try await GTFSNetworkRegistry.shared.refresh()

        let agencies: [Agency] = try await SupabaseService.shared.fetch(
            from: "agency",
            select: "agency_id,network_id,agency_name,network_type",
            order: "agency_name"
        )

        return await withTaskGroup(of: GtfsNetworkExpiration.self) { group in
            for agency in agencies {
                group.addTask {
                    await computeExpiration(for: agency)
                }
            }

            var results: [GtfsNetworkExpiration] = (published?.networks ?? []).map { network in
                let parsed = GTFSDateParser.parse(network.serviceEnd)
                let (status, days) = computeStatus(parsedDate: parsed)
                return GtfsNetworkExpiration(id: network.networkId, networkId: network.networkId, agencyName: network.name,
                    agencyId: network.networkId, expirationDate: network.serviceEnd, parsedExpirationDate: parsed,
                    daysUntilExpiration: days, status: status, calendarEndDate: network.serviceEnd, latestExceptionDate: nil)
            }
            results.reserveCapacity(agencies.count + results.count)
            for await item in group {
                results.append(item)
            }
            return results.sorted { $0.agencyName.localizedStandardCompare($1.agencyName) == .orderedAscending }
        }
    }

    private static func computeExpiration(for agency: Agency) async -> GtfsNetworkExpiration {
        let networkId = agency.networkId

        do {
            let calendarRows: [CalendarEndRow] = (try? await SupabaseService.shared.fetch(
                from: "calendar",
                query: ["network_id": "eq.\(networkId)"],
                select: "end_date",
                order: "end_date.desc",
                limit: 1
            )) ?? []

            let exceptionRows: [CalendarExceptionRow] = (try? await SupabaseService.shared.fetch(
                from: "calendar_dates",
                query: ["network_id": "eq.\(networkId)"],
                select: "date",
                order: "date.desc",
                limit: 100
            )) ?? []

            let calendarEndDate = calendarRows.first?.endDate
            let latestExceptionDate = exceptionRows.first?.date

            let actualExpiration = resolveExpirationDate(
                calendarEnd: calendarEndDate,
                latestException: latestExceptionDate
            )

            let parsed = GTFSDateParser.parse(actualExpiration)
            let (status, days) = computeStatus(parsedDate: parsed)

            return GtfsNetworkExpiration(
                id: networkId,
                networkId: networkId,
                agencyName: agency.agencyName,
                agencyId: agency.agencyId,
                expirationDate: actualExpiration,
                parsedExpirationDate: parsed,
                daysUntilExpiration: days,
                status: status,
                calendarEndDate: calendarEndDate,
                latestExceptionDate: latestExceptionDate
            )
        } catch {
            return GtfsNetworkExpiration(
                id: networkId,
                networkId: networkId,
                agencyName: agency.agencyName,
                agencyId: agency.agencyId,
                expirationDate: nil,
                parsedExpirationDate: nil,
                daysUntilExpiration: nil,
                status: .error,
                calendarEndDate: nil,
                latestExceptionDate: nil
            )
        }
    }

    private static func resolveExpirationDate(calendarEnd: String?, latestException: String?) -> String? {
        guard let latestException else { return calendarEnd }
        guard let calendarEnd else { return latestException }

        let exceptionDate = GTFSDateParser.parse(latestException)
        let calendarDate = GTFSDateParser.parse(calendarEnd)

        if let exceptionDate, let calendarDate {
            return exceptionDate > calendarDate ? latestException : calendarEnd
        }

        return latestException > calendarEnd ? latestException : calendarEnd
    }

    private static func computeStatus(parsedDate: Date?) -> (GtfsExpirationStatus, Int?) {
        guard let parsedDate else { return (.unknown, nil) }

        let today = Calendar.current.startOfDay(for: Date())
        let end = Calendar.current.startOfDay(for: parsedDate)
        let days = Calendar.current.dateComponents([.day], from: today, to: end).day ?? 0

        if days < 0 { return (.expired, days) }
        if days <= 7 { return (.critical, days) }
        if days <= 30 { return (.warning, days) }
        return (.ok, days)
    }
}

// MARK: - ViewModel

@MainActor
final class AdminGtfsCalendarViewModel: ObservableObject {
    @Published private(set) var networks: [GtfsNetworkExpiration] = []
    @Published private(set) var isLoading = false
    @Published private(set) var errorMessage: String?
    @Published var selectedMonth = Date()
    @Published var selectedDay: GtfsCalendarDay?

    var sortedNetworks: [GtfsNetworkExpiration] {
        networks.sorted { lhs, rhs in
            if lhs.status.sortPriority != rhs.status.sortPriority {
                return lhs.status.sortPriority < rhs.status.sortPriority
            }
            if let l = lhs.daysUntilExpiration, let r = rhs.daysUntilExpiration, l != r {
                return l < r
            }
            return lhs.agencyName.localizedStandardCompare(rhs.agencyName) == .orderedAscending
        }
    }

    func count(for status: GtfsExpirationStatus) -> Int {
        networks.filter { $0.status == status }.count
    }

    func calendarDays() -> [GtfsCalendarDay] {
        let calendar = Calendar.current
        let month = calendar.component(.month, from: selectedMonth)
        let year = calendar.component(.year, from: selectedMonth)

        guard let firstOfMonth = calendar.date(from: DateComponents(year: year, month: month, day: 1)),
              let lastOfMonth = calendar.date(byAdding: DateComponents(month: 1, day: -1), to: firstOfMonth) else {
            return []
        }

        var start = firstOfMonth
        let weekday = calendar.component(.weekday, from: start) // 1 = dimanche
        start = calendar.date(byAdding: .day, value: -(weekday - 1), to: start) ?? start

        var days: [GtfsCalendarDay] = []
        var current = start
        let today = calendar.startOfDay(for: Date())

        while current <= lastOfMonth || calendar.component(.weekday, from: current) != 1 {
            let matching = networks.filter { GTFSDateParser.isSameDay($0.parsedExpirationDate, current) }
            days.append(
                GtfsCalendarDay(
                    date: current,
                    isCurrentMonth: calendar.isDate(current, equalTo: firstOfMonth, toGranularity: .month),
                    isToday: calendar.isDate(current, inSameDayAs: today),
                    networks: matching
                )
            )
            guard let next = calendar.date(byAdding: .day, value: 1, to: current) else { break }
            current = next
            if days.count > 42 { break }
        }

        return days
    }

    func load() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        do {
            networks = try await GtfsCalendarService.fetchNetworkExpirations()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func shiftMonth(by delta: Int) {
        if let newMonth = Calendar.current.date(byAdding: .month, value: delta, to: selectedMonth) {
            selectedMonth = newMonth
        }
    }
}

// MARK: - Vue

struct AdminGtfsCalendarView: View {
    @StateObject private var vm = AdminGtfsCalendarViewModel()

    private static let monthNames = [
        "Janvier", "Février", "Mars", "Avril", "Mai", "Juin",
        "Juillet", "Août", "Septembre", "Octobre", "Novembre", "Décembre"
    ]
    private static let weekdays = ["Dim", "Lun", "Mar", "Mer", "Jeu", "Ven", "Sam"]

    var body: some View {
        Group {
            if vm.isLoading && vm.networks.isEmpty {
                ProgressView("Chargement du calendrier…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let error = vm.errorMessage, vm.networks.isEmpty {
                errorView(error)
            } else {
                content
            }
        }
        .navigationTitle("Calendrier GTFS")
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task { await vm.load() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(vm.isLoading)
            }
        }
        .refreshable { await vm.load() }
        .task { await vm.load() }
        .sheet(item: $vm.selectedDay) { day in
            dayDetailSheet(day)
        }
    }

    private var content: some View {
        List {
            Section {
                statsRow
            }
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)

            Section {
                calendarCard
            }
            .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
            .listRowBackground(Color.clear)

            Section("État des réseaux (\(vm.networks.count))") {
                ForEach(vm.sortedNetworks) { network in
                    GtfsNetworkExpirationRow(network: network)
                }
            }
        }
        .listStyle(.insetGrouped)
    }

    private var statsRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach([GtfsExpirationStatus.expired, .critical, .warning, .ok], id: \.rawValue) { status in
                    GtfsStatusStatCard(
                        title: status.label,
                        count: vm.count(for: status),
                        color: status.color,
                        icon: status.icon
                    )
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
    }

    private var calendarCard: some View {
        VStack(spacing: 12) {
            HStack {
                Button { vm.shiftMonth(by: -1) } label: {
                    Image(systemName: "chevron.left")
                        .font(.body.weight(.semibold))
                        .frame(width: 36, height: 36)
                        .background(Color(.tertiarySystemFill), in: Circle())
                }
                .buttonStyle(.plain)

                Spacer()

                Text(monthTitle)
                    .font(.headline)

                Spacer()

                Button { vm.shiftMonth(by: 1) } label: {
                    Image(systemName: "chevron.right")
                        .font(.body.weight(.semibold))
                        .frame(width: 36, height: 36)
                        .background(Color(.tertiarySystemFill), in: Circle())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 12)
            .padding(.top, 12)

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 7), spacing: 4) {
                ForEach(Self.weekdays, id: \.self) { day in
                    Text(day)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                }

                ForEach(vm.calendarDays()) { day in
                    GtfsCalendarDayCell(day: day) {
                        if day.hasExpiration {
                            vm.selectedDay = day
                        }
                    }
                }
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 12)
        }
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .padding(.horizontal, 16)
    }

    private var monthTitle: String {
        let calendar = Calendar.current
        let month = calendar.component(.month, from: vm.selectedMonth)
        let year = calendar.component(.year, from: vm.selectedMonth)
        let name = Self.monthNames[max(0, min(month - 1, 11))]
        return "\(name) \(year)"
    }

    private func errorView(_ message: String) -> some View {
        VStack(spacing: 20) {
            EmptyStateView(
                icon: "calendar.badge.exclamationmark",
                title: "Erreur de chargement",
                subtitle: message
            )
            Button("Réessayer") {
                Task { await vm.load() }
            }
            .buttonStyle(.borderedProminent)
        }
        .padding()
    }

    private func dayDetailSheet(_ day: GtfsCalendarDay) -> some View {
        NavigationStack {
            List(day.networks) { network in
                GtfsNetworkExpirationRow(network: network)
            }
            .navigationTitle(day.date.formatted(.dateTime.day().month(.wide).year()))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("OK") { vm.selectedDay = nil }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

// MARK: - Sous-vues

private struct GtfsStatusStatCard: View {
    let title: String
    let count: Int
    let color: Color
    let icon: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: icon)
                .foregroundStyle(color)
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .minimumScaleFactor(0.8)
            Text("\(count)")
                .font(.title3.bold())
        }
        .frame(width: 120, alignment: .leading)
        .padding(12)
        .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

private struct GtfsCalendarDayCell: View {
    let day: GtfsCalendarDay
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            VStack(spacing: 2) {
                Text("\(Calendar.current.component(.day, from: day.date))")
                    .font(.caption.weight(day.isToday ? .bold : .regular))
                    .foregroundStyle(day.isCurrentMonth ? .primary : .tertiary)

                if day.hasExpiration {
                    Text(day.networks.count > 1 ? "\(day.networks.count)" : abbreviatedName(day.networks[0].agencyName))
                        .font(.system(size: 8, weight: .semibold))
                        .lineLimit(1)
                        .foregroundStyle(day.networks[0].status.color)
                        .padding(.horizontal, 3)
                        .padding(.vertical, 1)
                        .background(day.networks[0].status.color.opacity(0.15), in: Capsule())
                }
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(cellBackground)
            .overlay {
                if day.isToday {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .stroke(Color.accentColor, lineWidth: 2)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(!day.hasExpiration)
    }

    private var cellBackground: Color {
        if day.hasExpiration { return Color.orange.opacity(0.12) }
        if day.isCurrentMonth { return Color(.systemBackground) }
        return Color(.tertiarySystemGroupedBackground)
    }

    private func abbreviatedName(_ name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        if trimmed.count <= 6 { return trimmed }
        return String(trimmed.prefix(6)) + "…"
    }
}

private struct GtfsNetworkExpirationRow: View {
    let network: GtfsNetworkExpiration

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: network.status.icon)
                .font(.body)
                .foregroundStyle(network.status.color)
                .frame(width: 22)

            VStack(alignment: .leading, spacing: 4) {
                Text(network.agencyName)
                    .font(.body.weight(.semibold))

                Text("ID \(network.networkId)")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Label {
                    Text(GTFSDateParser.formatted(network.parsedExpirationDate))
                } icon: {
                    Image(systemName: "calendar")
                }
                .font(.caption)
                .foregroundStyle(.secondary)

                if let daysLabel = network.daysLabel {
                    Text(daysLabel)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(network.status.color)
                }

                if let calendarEnd = network.calendarEndDate,
                   calendarEnd != network.expirationDate {
                    Text("Calendrier : \(GTFSDateParser.formatted(GTFSDateParser.parse(calendarEnd)))")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .padding(.vertical, 2)
    }
}
