import SwiftUI

// MARK: - ViewModel

@MainActor
final class AdminSurveyViewModel: ObservableObject {
    @Published var responses: [SurveyResponse] = []
    @Published var networkNames: [String: String] = [:]
    @Published var stats = SurveyStats()
    @Published var isSuperAdmin = false

    @Published var currentPage = 1
    @Published var itemsPerPage = 20
    @Published var selectedResponse: SurveyResponse?
    @Published var responsePendingDelete: SurveyResponse?

    @Published var isLoading = false
    @Published var actionLoading = false
    @Published var errorMessage: String?
    @Published var successMessage: String?

    var totalPages: Int {
        max(1, Int(ceil(Double(responses.count) / Double(itemsPerPage))))
    }

    var pagedResponses: [SurveyResponse] {
        let start = (currentPage - 1) * itemsPerPage
        guard start < responses.count else { return [] }
        return Array(responses[start..<min(start + itemsPerPage, responses.count)])
    }

    var negativeEmails: [SurveyResponse] {
        responses.filter { ($0.email?.isEmpty == false) && SurveyFormatting.isNegativeResponse($0) }
    }

    var positiveEmails: [SurveyResponse] {
        responses.filter { ($0.email?.isEmpty == false) && SurveyFormatting.isPositiveResponse($0) }
    }

    func reload() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            async let responsesTask = AdminSurveyAPI.loadResponses()
            async let networksTask = AdminSurveyAPI.loadNetworkNames()
            responses = try await responsesTask
            networkNames = try await networksTask
            stats = SurveyStats.compute(from: responses, networkNames: networkNames)
            if currentPage > totalPages {
                currentPage = max(1, totalPages)
            }
            if let userId = AuthStore.shared.currentUser?.id {
                isSuperAdmin = await AdminSurveyAPI.isSuperAdmin(userId: userId)
            }
        } catch {
            errorMessage = error.localizedDescription
            responses = []
            stats = SurveyStats()
        }
    }

    func deleteResponse(_ response: SurveyResponse) async {
        actionLoading = true
        errorMessage = nil
        defer { actionLoading = false }
        do {
            try await AdminSurveyAPI.deleteResponse(id: response.id)
            successMessage = "Réponse supprimée."
            selectedResponse = nil
            await reload()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func copyEmails(_ emails: [String]) {
        UIPasteboard.general.string = emails.joined(separator: "; ")
        successMessage = "\(emails.count) email(s) copié(s)."
    }
}

// MARK: - Vue

struct AdminSurveyView: View {
    @StateObject private var vm = AdminSurveyViewModel()

    var body: some View {
        Group {
            if vm.isLoading && vm.responses.isEmpty {
                ProgressView("Chargement…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                content
            }
        }
        .navigationTitle("Résultats sondage")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { Task { await vm.reload() } } label: {
                    Image(systemName: "arrow.clockwise")
                }
            }
        }
        .task { await vm.reload() }
        .refreshable { await vm.reload() }
        .sheet(item: $vm.selectedResponse) { response in
            AdminSurveyDetailSheet(
                response: response,
                networkName: response.networkId.flatMap { vm.networkNames[$0] } ?? response.networkId,
                isSuperAdmin: vm.isSuperAdmin,
                onDelete: {
                    vm.responsePendingDelete = response
                    vm.selectedResponse = nil
                }
            )
        }
        .alert("Supprimer cette réponse ?", isPresented: Binding(
            get: { vm.responsePendingDelete != nil },
            set: { if !$0 { vm.responsePendingDelete = nil } }
        )) {
            Button("Supprimer", role: .destructive) {
                if let response = vm.responsePendingDelete {
                    Task { await vm.deleteResponse(response) }
                }
            }
            Button("Annuler", role: .cancel) { vm.responsePendingDelete = nil }
        }
        .alert("Succès", isPresented: successBinding) {
            Button("OK", role: .cancel) { vm.successMessage = nil }
        } message: {
            Text(vm.successMessage ?? "")
        }
        .alert("Erreur", isPresented: errorBinding) {
            Button("OK", role: .cancel) { vm.errorMessage = nil }
        } message: {
            Text(vm.errorMessage ?? "")
        }
        .overlay {
            if vm.actionLoading {
                ProgressView()
            }
        }
    }

    private var successBinding: Binding<Bool> {
        Binding(get: { vm.successMessage != nil }, set: { if !$0 { vm.successMessage = nil } })
    }

    private var errorBinding: Binding<Bool> {
        Binding(get: { vm.errorMessage != nil }, set: { if !$0 { vm.errorMessage = nil } })
    }

    private var content: some View {
        List {
            Section {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Total des réponses")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text("\(vm.stats.total)")
                            .font(.title.bold())
                    }
                    Spacer()
                }
            }

            if vm.stats.total > 0 {
                satisfactionSection(
                    title: "Appréciez-vous l'application ?",
                    counts: vm.stats.apprecieApplication
                )
                satisfactionSection(
                    title: "Trouver votre trajet ?",
                    counts: vm.stats.trouverTrajet
                )
                satisfactionSection(
                    title: "Suivre votre bus ?",
                    counts: vm.stats.suivreBus
                )
                satisfactionSection(
                    title: "Gestion des favoris ?",
                    counts: vm.stats.gestionFavoris
                )

                distributionSection(title: "Genre", counts: vm.stats.byGender)
                distributionSection(title: "Âge", counts: vm.stats.byAge)
                distributionSection(title: "Réseaux (top 10)", counts: topNetworks(vm.stats.byNetwork, limit: 10))

                contactsSection
            }

            Section("Réponses récentes") {
                if vm.responses.isEmpty {
                    Text("Aucune réponse pour le moment.")
                        .foregroundStyle(.secondary)
                } else {
                    Picker("Par page", selection: $vm.itemsPerPage) {
                        Text("10").tag(10)
                        Text("20").tag(20)
                        Text("50").tag(50)
                    }
                    .onChange(of: vm.itemsPerPage) { _ in vm.currentPage = 1 }

                    ForEach(vm.pagedResponses) { response in
                        Button {
                            vm.selectedResponse = response
                        } label: {
                            responseRow(response)
                        }
                        .buttonStyle(.plain)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            if vm.isSuperAdmin {
                                Button(role: .destructive) {
                                    vm.responsePendingDelete = response
                                } label: {
                                    Label("Supprimer", systemImage: "trash")
                                }
                            }
                        }
                    }

                    if vm.totalPages > 1 {
                        HStack {
                            Button("Précédent") {
                                vm.currentPage = max(1, vm.currentPage - 1)
                            }
                            .disabled(vm.currentPage <= 1)
                            Spacer()
                            Text("\(vm.currentPage)/\(vm.totalPages)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("Suivant") {
                                vm.currentPage = min(vm.totalPages, vm.currentPage + 1)
                            }
                            .disabled(vm.currentPage >= vm.totalPages)
                        }
                    }
                }
            }
        }
    }

    private var contactsSection: some View {
        Section("Contacts pour suivi") {
            VStack(alignment: .leading, spacing: 8) {
                Label("Réponses négatives (\(vm.negativeEmails.count))", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                if vm.negativeEmails.isEmpty {
                    Text("Aucun email négatif.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(vm.negativeEmails.prefix(8)) { response in
                        emailRow(response.email, blurred: !vm.isSuperAdmin)
                    }
                    if vm.isSuperAdmin, !vm.negativeEmails.isEmpty {
                        Button("Copier tous les emails négatifs") {
                            vm.copyEmails(vm.negativeEmails.compactMap(\.email))
                        }
                        .font(.caption)
                    }
                }
            }
            .padding(.vertical, 4)

            VStack(alignment: .leading, spacing: 8) {
                Label("Réponses positives (\(vm.positiveEmails.count))", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                if vm.positiveEmails.isEmpty {
                    Text("Aucun email positif.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(vm.positiveEmails.prefix(8)) { response in
                        emailRow(response.email, blurred: !vm.isSuperAdmin)
                    }
                    if vm.isSuperAdmin, !vm.positiveEmails.isEmpty {
                        Button("Copier tous les emails positifs") {
                            vm.copyEmails(vm.positiveEmails.compactMap(\.email))
                        }
                        .font(.caption)
                    }
                }
            }
            .padding(.vertical, 4)
        }
    }

    @ViewBuilder
    private func emailRow(_ email: String?, blurred: Bool) -> some View {
        if let email {
            Text(email)
                .font(.caption)
                .blur(radius: blurred ? 6 : 0)
        }
    }

    private func responseRow(_ response: SurveyResponse) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(formattedDate(response.createdAt))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                sentimentBadge(for: response)
            }
            Text("\(response.gender) · \(response.age) ans")
                .font(.subheadline.weight(.medium))
            if let networkId = response.networkId {
                Text(vm.networkNames[networkId] ?? networkId)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text(SurveyFormatting.satisfactionLabel(response.apprecieApplication))
                .font(.caption)
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .background(Color.blue.opacity(0.12))
                .clipShape(Capsule())
            if let avis = response.avis.nilIfEmpty {
                Text(avis)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .padding(.vertical, 4)
    }

    private func satisfactionSection(title: String, counts: [String: Int]) -> some View {
        Section(title) {
            ForEach(SurveyFormatting.satisfactionOrder, id: \.self) { key in
                if let count = counts[key], count > 0 {
                    statBar(
                        label: SurveyFormatting.satisfactionLabel(key),
                        count: count,
                        total: vm.stats.total
                    )
                }
            }
        }
    }

    private func distributionSection(title: String, counts: [String: Int]) -> some View {
        Section(title) {
            ForEach(sortedCounts(counts), id: \.key) { item in
                statBar(label: item.key, count: item.value, total: vm.stats.total)
            }
        }
    }

    private func statBar(label: String, count: Int, total: Int) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(label)
                    .font(.caption)
                Spacer()
                Text("\(count) (\(percentage(count, total: total)))")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.gray.opacity(0.15))
                    Capsule()
                        .fill(Color.blue)
                        .frame(width: total > 0 ? geo.size.width * CGFloat(count) / CGFloat(total) : 0)
                }
            }
            .frame(height: 8)
        }
        .padding(.vertical, 2)
    }

    private func sentimentBadge(for response: SurveyResponse) -> some View {
        Group {
            if SurveyFormatting.isPositiveResponse(response) {
                Circle().fill(Color.green).frame(width: 10, height: 10)
            } else if SurveyFormatting.isNegativeResponse(response) {
                Circle().fill(Color.red).frame(width: 10, height: 10)
            } else {
                Circle().fill(Color.orange).frame(width: 10, height: 10)
            }
        }
    }

    private func sortedCounts(_ counts: [String: Int]) -> [(key: String, value: Int)] {
        counts.sorted { $0.value > $1.value }.map { (key: $0.key, value: $0.value) }
    }

    private func topNetworks(_ counts: [String: Int], limit: Int) -> [String: Int] {
        Dictionary(uniqueKeysWithValues: sortedCounts(counts).prefix(limit).map { ($0.key, $0.value) })
    }

    private func percentage(_ count: Int, total: Int) -> String {
        guard total > 0 else { return "0%" }
        return String(format: "%.0f%%", (Double(count) / Double(total)) * 100)
    }

    private func formattedDate(_ date: Date?) -> String {
        guard let date else { return "—" }
        return date.formatted(date: .abbreviated, time: .shortened)
    }
}

// MARK: - Détail

private struct AdminSurveyDetailSheet: View {
    let response: SurveyResponse
    let networkName: String?
    let isSuperAdmin: Bool
    let onDelete: () -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("Informations") {
                    LabeledContent("Date", value: response.createdAt?.formatted(date: .long, time: .shortened) ?? "—")
                    LabeledContent("Genre", value: response.gender)
                    LabeledContent("Âge", value: "\(response.age) ans")
                    LabeledContent("Tranche", value: SurveyFormatting.ageGroup(for: response.age))
                    LabeledContent("Réseau", value: networkName ?? "Non spécifié")
                    if let email = response.email {
                        LabeledContent("Email") {
                            Text(email)
                                .blur(radius: isSuperAdmin ? 0 : 6)
                        }
                    }
                }

                Section("Satisfaction") {
                    satisfactionRow("Application", response.apprecieApplication)
                    satisfactionRow("Trouver trajet", response.trouverTrajet)
                    satisfactionRow("Suivre bus", response.suivreBus)
                    satisfactionRow("Favoris", response.gestionFavoris)
                }

                if let comment = response.commentConnu?.nilIfEmpty {
                    Section("Comment connu") {
                        Text(comment)
                    }
                }

                Section("Avis") {
                    Text(response.avis)
                }
            }
            .navigationTitle("Réponse #\(response.id.prefix(8))")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Fermer") { dismiss() }
                }
                if isSuperAdmin {
                    ToolbarItem(placement: .destructiveAction) {
                        Button("Supprimer", role: .destructive, action: onDelete)
                    }
                }
            }
        }
    }

    private func satisfactionRow(_ title: String, _ key: String) -> some View {
        LabeledContent(title) {
            Text(SurveyFormatting.satisfactionLabel(key))
                .font(.caption.weight(.medium))
        }
    }
}

private extension String {
    var nilIfEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
