import SwiftUI

// MARK: - API Cityway (OperatorsInfo.js)

private enum CitywayOperatorsAPI {
    static let endpoint = URL(string: "https://api.oisemob.cityway.fr/api/transport/v3/operator/GetOperatorsInformations/json")!

    static func fetchOperators() async throws -> [TransportOperatorInfo] {
        var request = URLRequest(url: endpoint)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            throw CitywayOperatorsError.http(code)
        }

        let decoded = try JSONDecoder().decode(CitywayOperatorsResponse.self, from: data)
        guard decoded.statusCode == 200, let operators = decoded.data else {
            throw CitywayOperatorsError.invalidPayload
        }
        return operators
    }
}

private enum CitywayOperatorsError: LocalizedError {
    case http(Int)
    case invalidPayload

    var errorDescription: String? {
        switch self {
        case .http(let code):
            return "Erreur HTTP \(code)"
        case .invalidPayload:
            return "Données invalides reçues de l'API"
        }
    }
}

struct CitywayOperatorsResponse: Decodable {
    let statusCode: Int
    let data: [TransportOperatorInfo]?

    enum CodingKeys: String, CodingKey {
        case statusCode = "StatusCode"
        case data = "Data"
    }
}

struct TransportOperatorInfo: Decodable, Identifiable, Hashable {
    let id: Int
    let name: String
    let code: String
    let lastImport: String?

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case name = "Name"
        case code = "Code"
        case lastImport = "LastImport"
    }
}

// MARK: - Dates & statut import (aligné React)

enum OperatorImportStatus: String {
    case upToDate
    case recent
    case old
    case veryOld
    case unknown

    var label: String {
        switch self {
        case .upToDate: return "À jour"
        case .recent: return "Récent"
        case .old: return "Ancien"
        case .veryOld: return "Très ancien"
        case .unknown: return "Non disponible"
        }
    }

    var color: Color {
        switch self {
        case .upToDate: return .green
        case .recent: return .yellow
        case .old: return .orange
        case .veryOld: return .red
        case .unknown: return .gray
        }
    }

    var backgroundColor: Color {
        color.opacity(0.15)
    }
}

enum OperatorImportDateParser {
    private static let frenchMonths: [String: Int] = [
        "janv": 0, "févr": 1, "mars": 2, "avr": 3, "mai": 4, "juin": 5,
        "juil": 6, "août": 7, "sept": 8, "oct": 9, "nov": 10, "déc": 11
    ]

    static func parse(_ raw: String?) -> Date? {
        guard let raw, !raw.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }

        let clean = raw.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        let parts = clean.split(separator: " ").map(String.init)
        guard parts.count >= 4,
              let month = frenchMonths[parts[0]],
              let day = Int(parts[1]),
              let year = Int(parts[2]) else { return nil }

        var date = DateComponents(calendar: .current, year: year, month: month + 1, day: day).date ?? Date()
        if parts.count > 3, let time = parseTime(parts[3]) {
            date = Calendar.current.date(bySettingHour: time.hour, minute: time.minute, second: 0, of: date) ?? date
        }
        return date
    }

    private static func parseTime(_ time: String) -> (hour: Int, minute: Int)? {
        let pattern = #"(\d+):(\d+)([AP]M)"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: time, range: NSRange(time.startIndex..., in: time)),
              match.numberOfRanges == 4,
              let hRange = Range(match.range(at: 1), in: time),
              let mRange = Range(match.range(at: 2), in: time),
              let apRange = Range(match.range(at: 3), in: time),
              var hours = Int(time[hRange]),
              let minutes = Int(time[mRange]) else { return nil }

        let ampm = String(time[apRange])
        if ampm == "PM", hours != 12 { hours += 12 }
        if ampm == "AM", hours == 12 { hours = 0 }
        return (hours, minutes)
    }

    static func formattedDisplay(_ raw: String?) -> String {
        guard let date = parse(raw) else {
            return raw?.isEmpty == false ? (raw ?? "") : "Non disponible"
        }
        return date.formatted(.dateTime.day().month(.twoDigits).year().hour().minute())
    }

    static func status(for raw: String?) -> OperatorImportStatus {
        guard let date = parse(raw) else { return .unknown }
        let days = Date().timeIntervalSince(date) / 86_400
        if days <= 1 { return .upToDate }
        if days <= 7 { return .recent }
        if days <= 30 { return .old }
        return .veryOld
    }
}

// MARK: - ViewModel

enum OperatorSortField: String, CaseIterable, Identifiable {
    case lastImport
    case name
    case code

    var id: String { rawValue }

    var title: String {
        switch self {
        case .lastImport: return "Dernière importation"
        case .name: return "Nom"
        case .code: return "Code"
        }
    }
}

enum OperatorStatusFilter: String, CaseIterable, Identifiable {
    case all
    case upToDate
    case veryOld
    case noData

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "Tous les statuts"
        case .upToDate: return "À jour"
        case .veryOld: return "Anciens"
        case .noData: return "Sans données"
        }
    }
}

@MainActor
final class AdminOperatorsViewModel: ObservableObject {
    @Published private(set) var operators: [TransportOperatorInfo] = []
    @Published private(set) var isLoading = false
    @Published private(set) var errorMessage: String?
    @Published var searchText = ""
    @Published var sortField: OperatorSortField = .lastImport
    @Published var sortAscending = false
    @Published var statusFilter: OperatorStatusFilter = .all

    var stats: (total: Int, upToDate: Int, veryOld: Int, noData: Int) {
        (
            total: operators.count,
            upToDate: operators.filter { OperatorImportDateParser.status(for: $0.lastImport) == .upToDate }.count,
            veryOld: operators.filter { OperatorImportDateParser.status(for: $0.lastImport) == .veryOld }.count,
            noData: operators.filter { $0.lastImport == nil || $0.lastImport?.isEmpty == true }.count
        )
    }

    var filteredOperators: [TransportOperatorInfo] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        let filtered = operators.filter { op in
            let matchesSearch = query.isEmpty
                || op.name.lowercased().contains(query)
                || op.code.lowercased().contains(query)

            guard matchesSearch else { return false }

            switch statusFilter {
            case .all:
                return true
            case .upToDate:
                return OperatorImportDateParser.status(for: op.lastImport) == .upToDate
            case .veryOld:
                return OperatorImportDateParser.status(for: op.lastImport) == .veryOld
            case .noData:
                return op.lastImport == nil || op.lastImport?.isEmpty == true
            }
        }

        return filtered.sorted { lhs, rhs in
            let ordered: Bool
            switch sortField {
            case .name:
                ordered = lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            case .code:
                ordered = lhs.code.localizedStandardCompare(rhs.code) == .orderedAscending
            case .lastImport:
                let lDate = OperatorImportDateParser.parse(lhs.lastImport) ?? .distantPast
                let rDate = OperatorImportDateParser.parse(rhs.lastImport) ?? .distantPast
                ordered = lDate < rDate
            }
            return sortAscending ? ordered : !ordered
        }
    }

    func load() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        do {
            operators = try await CitywayOperatorsAPI.fetchOperators()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - Vue

struct AdminOperatorsView: View {
    @StateObject private var vm = AdminOperatorsViewModel()
    @State private var showFilters = false

    var body: some View {
        Group {
            if vm.isLoading && vm.operators.isEmpty {
                ProgressView("Chargement des opérateurs…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let error = vm.errorMessage, vm.operators.isEmpty {
                errorState(error)
            } else {
                operatorsList
            }
        }
        .navigationTitle("Opérateurs")
        .navigationBarTitleDisplayMode(.large)
        .searchable(text: $vm.searchText, prompt: "Nom ou code")
        .toolbar { toolbarContent }
        .refreshable { await vm.load() }
        .task { await vm.load() }
        .sheet(isPresented: $showFilters) { filtersSheet }
    }

    // MARK: Liste

    private var operatorsList: some View {
        List {
            Section {
                statsGrid
            }
            .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
            .listRowBackground(Color.clear)

            if vm.filteredOperators.isEmpty {
                Section {
                    EmptyStateView(
                        icon: "doc.text.magnifyingglass",
                        title: "Aucun opérateur",
                        subtitle: "Modifiez la recherche ou les filtres."
                    )
                    .listRowBackground(Color.clear)
                }
            } else {
                Section {
                    ForEach(vm.filteredOperators) { op in
                        OperatorRowView(operatorInfo: op)
                    }
                } header: {
                    Text("\(vm.filteredOperators.count) sur \(vm.operators.count)")
                } footer: {
                    Text("Données API Oise Mobilité")
                        .frame(maxWidth: .infinity)
                }
            }
        }
        .listStyle(.insetGrouped)
    }

    private var statsGrid: some View {
        let s = vm.stats
        return LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
            OperatorStatCard(title: "Total", value: s.total, color: .blue, icon: "building.2.fill")
            OperatorStatCard(title: "À jour", value: s.upToDate, color: .green, icon: "checkmark.circle.fill")
            OperatorStatCard(title: "Anciens", value: s.veryOld, color: .red, icon: "exclamationmark.circle.fill")
            OperatorStatCard(title: "Sans données", value: s.noData, color: .gray, icon: "tray.fill")
        }
        .padding(.horizontal, 16)
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Button {
                Task { await vm.load() }
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .disabled(vm.isLoading)
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button { showFilters = true } label: {
                Image(systemName: "line.3.horizontal.decrease.circle")
            }
        }
    }

    private func errorState(_ message: String) -> some View {
        VStack(spacing: 20) {
            EmptyStateView(
                icon: "wifi.exclamationmark",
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

    private var filtersSheet: some View {
        NavigationStack {
            Form {
                Section("Statut") {
                    Picker("Filtrer", selection: $vm.statusFilter) {
                        ForEach(OperatorStatusFilter.allCases) { filter in
                            Text(filter.title).tag(filter)
                        }
                    }
                    .pickerStyle(.inline)
                }

                Section("Tri") {
                    Picker("Trier par", selection: $vm.sortField) {
                        ForEach(OperatorSortField.allCases) { field in
                            Text(field.title).tag(field)
                        }
                    }

                    Toggle("Ordre croissant", isOn: $vm.sortAscending)
                }
            }
            .navigationTitle("Filtres")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("OK") { showFilters = false }
                }
            }
        }
        .presentationDetents([.medium])
    }
}

// MARK: - Sous-vues

private struct OperatorStatCard: View {
    let title: String
    let value: Int
    let color: Color
    let icon: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Image(systemName: icon)
                .font(.body.weight(.semibold))
                .foregroundStyle(color)
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("\(value)")
                .font(.title2.bold())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(color.opacity(0.1), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

private struct OperatorRowView: View {
    let operatorInfo: TransportOperatorInfo

    private var status: OperatorImportStatus {
        OperatorImportDateParser.status(for: operatorInfo.lastImport)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                Circle()
                    .fill(Color.blue.opacity(0.12))
                    .frame(width: 44, height: 44)
                Image(systemName: "bus.fill")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.blue)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(operatorInfo.name)
                    .font(.body.weight(.semibold))

                HStack(spacing: 8) {
                    Text(operatorInfo.code)
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color(.tertiarySystemFill), in: Capsule())

                    Text(status.label)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(status.color)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(status.backgroundColor, in: Capsule())
                }

                Text(OperatorImportDateParser.formattedDisplay(operatorInfo.lastImport))
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Text("ID \(operatorInfo.id)")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 4)
    }
}
