import SwiftUI

// MARK: - ViewModel

@MainActor
final class AdminSpecialModalsViewModel: ObservableObject {
    @Published var modals: [SpecialModal] = []
    @Published var isLoading = false
    @Published var actionLoadingId: String?
    @Published var errorMessage: String?
    @Published var successMessage: String?
    @Published var showFacebookPreview = false
    @Published var pendingTrigger: SpecialModal?
    @Published var pendingDeactivate: SpecialModal?

    func reload() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            modals = try await SpecialModalsAPI.loadAll()
        } catch {
            errorMessage = error.localizedDescription
            modals = []
        }
    }

    func trigger(_ modal: SpecialModal) async {
        actionLoadingId = modal.id
        errorMessage = nil
        defer {
            actionLoadingId = nil
            pendingTrigger = nil
        }
        do {
            let updated = try await SpecialModalsAPI.trigger(id: modal.id)
            if let idx = modals.firstIndex(where: { $0.id == updated.id }) {
                modals[idx] = updated
            } else {
                await reload()
            }
            successMessage = "Modale déclenchée pour tous (campagne #\(updated.campaignVersion))."
            await SpecialModalsStore.shared.refresh()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func deactivate(_ modal: SpecialModal) async {
        actionLoadingId = modal.id
        errorMessage = nil
        defer {
            actionLoadingId = nil
            pendingDeactivate = nil
        }
        do {
            let updated = try await SpecialModalsAPI.deactivate(id: modal.id)
            if let idx = modals.firstIndex(where: { $0.id == updated.id }) {
                modals[idx] = updated
            } else {
                await reload()
            }
            successMessage = "Modale désactivée."
            await SpecialModalsStore.shared.refresh()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - Vue

struct AdminSpecialModalsView: View {
    @StateObject private var vm = AdminSpecialModalsViewModel()

    var body: some View {
        Group {
            if vm.isLoading && vm.modals.isEmpty {
                ProgressView("Chargement…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                listContent
            }
        }
        .navigationTitle("Modales spéciales")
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
        .overlay {
            if vm.showFacebookPreview {
                FacebookFollowPromoOverlay(isPresented: $vm.showFacebookPreview)
            }
        }
        .alert("Déclencher pour tous ?", isPresented: Binding(
            get: { vm.pendingTrigger != nil },
            set: { if !$0 { vm.pendingTrigger = nil } }
        )) {
            Button("Annuler", role: .cancel) { vm.pendingTrigger = nil }
            Button("Déclencher") {
                if let modal = vm.pendingTrigger {
                    Task { await vm.trigger(modal) }
                }
            }
        } message: {
            Text("Tous les utilisateurs verront cette modale une fois (même ceux qui l’ont déjà fermée).")
        }
        .alert("Désactiver la modale ?", isPresented: Binding(
            get: { vm.pendingDeactivate != nil },
            set: { if !$0 { vm.pendingDeactivate = nil } }
        )) {
            Button("Annuler", role: .cancel) { vm.pendingDeactivate = nil }
            Button("Désactiver", role: .destructive) {
                if let modal = vm.pendingDeactivate {
                    Task { await vm.deactivate(modal) }
                }
            }
        } message: {
            Text("Les utilisateurs qui ne l’ont pas encore vue ne la verront plus.")
        }
        .alert("OK", isPresented: Binding(
            get: { vm.successMessage != nil },
            set: { if !$0 { vm.successMessage = nil } }
        )) {
            Button("OK", role: .cancel) { vm.successMessage = nil }
        } message: {
            Text(vm.successMessage ?? "")
        }
        .alert("Erreur", isPresented: Binding(
            get: { vm.errorMessage != nil },
            set: { if !$0 { vm.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) { vm.errorMessage = nil }
        } message: {
            Text(vm.errorMessage ?? "")
        }
    }

    private var listContent: some View {
        List {
            Section {
                Text("Déclenche une modale intégrée à l’app pour tous les utilisateurs. Chaque déclenchement lance une nouvelle campagne.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .listRowBackground(Color.clear)
            }

            if vm.modals.isEmpty {
                Section {
                    EmptyStateView(
                        icon: "rectangle.on.rectangle.angled",
                        title: "Aucune modale",
                        subtitle: "Appliquez la migration SQL special_modals puis actualisez."
                    )
                    .listRowBackground(Color.clear)
                }
            } else {
                Section("Disponibles") {
                    ForEach(vm.modals) { modal in
                        specialModalCard(modal)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
    }

    @ViewBuilder
    private func specialModalCard(_ modal: SpecialModal) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                ZStack {
                    Circle()
                        .fill(BusConnectSocialLinks.facebookColor)
                        .frame(width: 44, height: 44)
                    Image("icon-facebook-white")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 20, height: 20)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text(modal.title)
                        .font(.headline)
                    if let subtitle = modal.subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer(minLength: 0)

                statusBadge(modal)
            }

            HStack(spacing: 12) {
                Label("Campagne #\(modal.campaignVersion)", systemImage: "number")
                if let date = modal.lastTriggeredAt {
                    Label(date.formatted(date: .abbreviated, time: .shortened), systemImage: "clock")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)

            HStack(spacing: 10) {
                Button {
                    vm.showFacebookPreview = true
                } label: {
                    Label("Aperçu", systemImage: "eye")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)

                if modal.isActive {
                    Button(role: .destructive) {
                        vm.pendingDeactivate = modal
                    } label: {
                        Label("Désactiver", systemImage: "pause.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(vm.actionLoadingId == modal.id)
                }
            }

            Button {
                vm.pendingTrigger = modal
            } label: {
                HStack {
                    if vm.actionLoadingId == modal.id {
                        ProgressView()
                    } else {
                        Image(systemName: "bolt.fill")
                    }
                    Text("Déclencher pour tous")
                        .fontWeight(.semibold)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
            }
            .buttonStyle(.borderedProminent)
            .tint(BusConnectSocialLinks.facebookColor)
            .disabled(vm.actionLoadingId == modal.id)
        }
        .padding(.vertical, 6)
    }

    private func statusBadge(_ modal: SpecialModal) -> some View {
        Text(modal.isActive ? "Active" : "Inactive")
            .font(.caption2.weight(.bold))
            .foregroundStyle(modal.isActive ? .white : .secondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                modal.isActive ? Color.green : Color(.tertiarySystemFill),
                in: Capsule()
            )
    }
}
