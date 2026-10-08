import SwiftUI

// MARK: - ViewModel

@MainActor
final class AdminMouvementSocialEventsViewModel: ObservableObject {
    @Published var events: [MouvementSocialEvent] = []
    @Published var isLoading = false
    @Published var actionLoading = false
    @Published var errorMessage: String?
    @Published var successMessage: String?

    @Published var showEditor = false
    @Published var editingEvent: MouvementSocialEvent?
    @Published var form = MouvementSocialEventForm()
    @Published var eventPendingDelete: MouvementSocialEvent?

    func reload() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            events = try await AdminMouvementSocialAPI.loadEvents()
        } catch {
            errorMessage = error.localizedDescription
            events = []
        }
    }

    func beginCreate() {
        editingEvent = nil
        form = MouvementSocialEventForm()
        showEditor = true
    }

    func beginEdit(_ event: MouvementSocialEvent) {
        editingEvent = event
        form = MouvementSocialEventForm(event: event)
        showEditor = true
    }

    func saveEditor() async -> Bool {
        guard form.isValid else {
            errorMessage = "Remplissez tous les champs obligatoires (slug, date, message, navbar)."
            return false
        }
        actionLoading = true
        errorMessage = nil
        defer { actionLoading = false }
        do {
            if let editingEvent {
                try await AdminMouvementSocialAPI.updateEvent(id: editingEvent.id, form: form)
                successMessage = "Événement mis à jour."
            } else {
                _ = try await AdminMouvementSocialAPI.createFullEvent(form: form)
                successMessage = "Événement créé."
            }
            showEditor = false
            await reload()
            return true
        } catch {
            let message = error.localizedDescription.lowercased()
            if message.contains("duplicate") || message.contains("23505") {
                errorMessage = "Ce slug existe déjà."
            } else {
                errorMessage = error.localizedDescription
            }
            return false
        }
    }

    func changeStatus(_ event: MouvementSocialEvent, status: String) async {
        actionLoading = true
        errorMessage = nil
        defer { actionLoading = false }
        do {
            try await AdminMouvementSocialAPI.updateEventStatus(id: event.id, status: status)
            successMessage = "Statut mis à jour."
            await reload()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func deleteEvent(_ event: MouvementSocialEvent) async {
        actionLoading = true
        errorMessage = nil
        defer { actionLoading = false }
        do {
            try await AdminMouvementSocialAPI.deleteEvent(id: event.id)
            eventPendingDelete = nil
            successMessage = "Événement supprimé."
            await reload()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - Vue principale

struct AdminMouvementSocialEventsView: View {
    @StateObject private var vm = AdminMouvementSocialEventsViewModel()

    var body: some View {
        Group {
            if vm.isLoading && vm.events.isEmpty {
                ProgressView("Chargement…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                content
            }
        }
        .navigationTitle("Événements MS")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { Task { await vm.reload() } } label: {
                    Image(systemName: "arrow.clockwise")
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button(action: vm.beginCreate) {
                    Image(systemName: "plus")
                }
            }
        }
        .task { await vm.reload() }
        .refreshable { await vm.reload() }
        .sheet(isPresented: $vm.showEditor) {
            AdminMSEventEditorSheet(
                form: $vm.form,
                isEditing: vm.editingEvent != nil,
                isSaving: vm.actionLoading,
                onCancel: { vm.showEditor = false },
                onSave: { await vm.saveEditor() }
            )
        }
        .alert("Supprimer l'événement ?", isPresented: Binding(
            get: { vm.eventPendingDelete != nil },
            set: { if !$0 { vm.eventPendingDelete = nil } }
        )) {
            Button("Supprimer", role: .destructive) {
                if let event = vm.eventPendingDelete {
                    Task { await vm.deleteEvent(event) }
                }
            }
            Button("Annuler", role: .cancel) { vm.eventPendingDelete = nil }
        } message: {
            if let event = vm.eventPendingDelete {
                Text("Supprimer /ms/\(event.slug) ? Cette action est irréversible.")
            }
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
    }

    private var successBinding: Binding<Bool> {
        Binding(get: { vm.successMessage != nil }, set: { if !$0 { vm.successMessage = nil } })
    }

    private var errorBinding: Binding<Bool> {
        Binding(get: { vm.errorMessage != nil && !vm.showEditor }, set: { if !$0 { vm.errorMessage = nil } })
    }

    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Gestion des Mouvements Sociaux")
                        .font(.title2.bold())
                    Text("Créez et gérez plusieurs pages de mouvement social (/ms/1809, /ms/1909, etc.)")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                if vm.events.isEmpty {
                    EmptyStateView(
                        icon: "calendar.badge.minus",
                        title: "Aucun événement",
                        subtitle: "Créez votre premier événement de mouvement social."
                    )
                    .padding(.vertical, 24)
                } else {
                    ForEach(vm.events) { event in
                        AdminMSEventRow(
                            event: event,
                            isBusy: vm.actionLoading,
                            onEdit: { vm.beginEdit(event) },
                            onStatusChange: { status in
                                Task { await vm.changeStatus(event, status: status) }
                            },
                            onDelete: { vm.eventPendingDelete = event }
                        )
                    }
                }
            }
            .padding()
        }
    }
}

// MARK: - Ligne événement

private struct AdminMSEventRow: View {
    let event: MouvementSocialEvent
    let isBusy: Bool
    let onEdit: () -> Void
    let onStatusChange: (String) -> Void
    let onDelete: () -> Void

    private var status: MouvementSocialEventStatus {
        MouvementSocialEventStatus(rawValue: event.status) ?? .draft
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text("/ms/\(event.slug)")
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color(.tertiarySystemFill))
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                        if event.status == "active", let url = MouvementSocialFormatting.publicPageURL(slug: event.slug) {
                            Link(destination: url) {
                                Image(systemName: "arrow.up.right.square")
                                    .font(.caption)
                            }
                        }
                    }
                    Text(event.pageTitle)
                        .font(.headline)
                    Text(event.pageDate)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(status.label)
                    .font(.caption2.weight(.medium))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(status.color.opacity(0.15))
                    .foregroundStyle(status.color)
                    .clipShape(Capsule())
            }

            if let updatedAt = event.updatedAt {
                Text("Modifié le \(MouvementSocialFormatting.date(updatedAt))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 8) {
                Button(action: onEdit) {
                    Label("Modifier", systemImage: "pencil")
                        .font(.caption)
                }
                .buttonStyle(.bordered)

                Picker("Statut", selection: Binding(
                    get: { event.status },
                    set: { onStatusChange($0) }
                )) {
                    ForEach(MouvementSocialEventStatus.allCases) { item in
                        Text(item.label).tag(item.rawValue)
                    }
                }
                .pickerStyle(.menu)
                .disabled(isBusy)

                Spacer()

                Button(role: .destructive, action: onDelete) {
                    Image(systemName: "trash")
                }
                .buttonStyle(.bordered)
                .disabled(isBusy)
            }
        }
        .padding()
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }
}

// MARK: - Éditeur

private struct AdminMSEventEditorSheet: View {
    @Binding var form: MouvementSocialEventForm
    let isEditing: Bool
    let isSaving: Bool
    let onCancel: () -> Void
    let onSave: () async -> Bool

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    slugSection
                    headerSection
                    messageSection
                    displayOrderSection
                    navbarColorsSection
                    navbarContentSection
                }
                .padding()
            }
            .navigationTitle(isEditing ? "Modifier l'événement" : "Nouvel événement")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Annuler", action: onCancel)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        Task { _ = await onSave() }
                    } label: {
                        if isSaving {
                            ProgressView()
                        } else {
                            Text("Sauvegarder")
                        }
                    }
                    .disabled(isSaving)
                }
            }
        }
    }

    private var slugSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Slug (ID URL) *").font(.caption.weight(.medium))
                    HStack {
                        Text("/ms").foregroundStyle(.secondary)
                        TextField("1809", text: $form.slug)
                            .keyboardType(.numberPad)
                            .textFieldStyle(.roundedBorder)
                            .disabled(isEditing)
                            .onChange(of: form.slug) { newValue in
                                form.slug = String(newValue.filter(\.isNumber).prefix(4))
                            }
                    }
                    Text("4 chiffres uniquement (ex: 1809 → /ms/1809)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Statut").font(.caption.weight(.medium))
                    Picker("Statut", selection: $form.status) {
                        ForEach(MouvementSocialEventStatus.allCases) { item in
                            Text(item.label).tag(item.rawValue)
                        }
                    }
                    .pickerStyle(.menu)
                }
            }
        }
        .adminMSSection()
    }

    private var headerSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("En-tête de page").font(.headline)
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Titre de la page").font(.caption.weight(.medium))
                    TextField("Mouvement Social", text: $form.pageTitle)
                        .textFieldStyle(.roundedBorder)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Date (Header) *").font(.caption.weight(.medium))
                    TextField("Jeudi 18 septembre 2025", text: $form.pageDate)
                        .textFieldStyle(.roundedBorder)
                }
            }
        }
        .adminMSSection()
    }

    private var messageSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Message public").font(.headline)
            VStack(alignment: .leading, spacing: 4) {
                Text("Titre du message").font(.caption.weight(.medium))
                TextField("Mouvement social national", text: $form.messageTitle)
                    .textFieldStyle(.roundedBorder)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Contenu du message *").font(.caption.weight(.medium))
                TextEditor(text: $form.messageContent)
                    .frame(minHeight: 100)
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(.separator)))
            }
        }
        .adminMSSection()
    }

    private var displayOrderSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Ordre d'affichage").font(.caption.weight(.medium))
            TextField("0", value: $form.displayOrder, format: .number)
                .keyboardType(.numberPad)
                .textFieldStyle(.roundedBorder)
            Text("Ordre dans les listes (0 = premier)")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .adminMSSection()
    }

    private var navbarColorsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Couleurs de la navbar").font(.headline)

            LinearGradient(
                colors: [
                    MouvementSocialNavbarColors.color(form.navbarGradientFrom),
                    MouvementSocialNavbarColors.color(form.navbarGradientTo)
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
            .frame(height: 44)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay {
                Text("Aperçu de la navbar")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
            }

            colorPicker(title: "Couleur début (clair)", selection: $form.navbarGradientFrom, options: MouvementSocialNavbarColors.lightFrom)
            colorPicker(title: "Couleur fin (clair)", selection: $form.navbarGradientTo, options: MouvementSocialNavbarColors.lightTo)
            colorPicker(title: "Couleur début (sombre)", selection: $form.navbarGradientDarkFrom, options: MouvementSocialNavbarColors.darkFrom)
            colorPicker(title: "Couleur fin (sombre)", selection: $form.navbarGradientDarkTo, options: MouvementSocialNavbarColors.darkTo)
        }
        .adminMSSection()
    }

    private var navbarContentSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Contenu de la navbar").font(.headline)
            VStack(alignment: .leading, spacing: 4) {
                Text("Titre de la navbar * (affiché en gras)").font(.caption.weight(.medium))
                TextField("Jeudi 18 septembre 2025", text: $form.navbarTitle)
                    .textFieldStyle(.roundedBorder)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Contenu de la navbar *").font(.caption.weight(.medium))
                TextEditor(text: $form.navbarContent)
                    .frame(minHeight: 70)
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(.separator)))
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Aperçu").font(.caption).foregroundStyle(.secondary)
                Text("\(form.navbarTitle.isEmpty ? "Titre" : form.navbarTitle) - \(form.navbarContent.isEmpty ? "Contenu" : form.navbarContent)")
                    .font(.subheadline)
            }
            .padding()
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.tertiarySystemGroupedBackground))
            .clipShape(RoundedRectangle(cornerRadius: 8))
        }
        .adminMSSection()
    }

    private func colorPicker(title: String, selection: Binding<String>, options: [String]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption.weight(.medium))
            Picker(title, selection: selection) {
                ForEach(options, id: \.self) { option in
                    HStack {
                        Circle()
                            .fill(MouvementSocialNavbarColors.color(option))
                            .frame(width: 12, height: 12)
                        Text(option)
                    }
                    .tag(option)
                }
            }
            .pickerStyle(.menu)
        }
    }
}

private extension View {
    func adminMSSection() -> some View {
        padding()
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground))
            .clipShape(RoundedRectangle(cornerRadius: 12))
    }
}
