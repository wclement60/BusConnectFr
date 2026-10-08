import SwiftUI

struct KidnappingAlertDetailsView: View {
    let alert: KidnappingAlert

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var auth = AuthStore.shared

    @State private var selectedPhotoIndex = 0
    @State private var showPhotoViewer = false

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                if let photos = alert.photoUrls, !photos.isEmpty {
                    photoSection(photos: photos)
                }

                if let childDescription = alert.childDescription, !childDescription.isEmpty {
                    infoCard(
                        title: "Description de l'enfant",
                        systemImage: "info.circle.fill",
                        tint: .green,
                        text: childDescription
                    )
                }

                if let circumstances = alert.circumstances, !circumstances.isEmpty {
                    infoCard(
                        title: "Circonstances de la disparition",
                        systemImage: nil,
                        tint: .primary,
                        text: circumstances
                    )
                }

                detailedInfoCard
                emergencyContactCard
                publicationCard
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 20)
        }
        .background(Color(.systemGroupedBackground))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button {
                    KidnappingAlertRouter.shared.clearPendingAlert()
                    dismiss()
                } label: {
                    Label("Retour", systemImage: "chevron.left")
                }
            }
            ToolbarItem(placement: .principal) {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                    Text("ALERTE ENLÈVEMENT")
                        .font(.headline)
                }
                .foregroundStyle(.white)
            }
        }
        .toolbarBackground(Color.red, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .tint(.white)
        .task {
            await KidnappingAlertsService.markAsViewed(
                alertId: alert.id,
                userId: auth.currentUser?.id
            )
        }
        .sheet(isPresented: $showPhotoViewer) {
            if let photos = alert.photoUrls, !photos.isEmpty {
                KidnappingAlertPhotoViewer(
                    photos: photos,
                    selectedIndex: $selectedPhotoIndex
                )
            }
        }
    }

    private func photoSection(photos: [String]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                ForEach(Array(photos.enumerated()), id: \.offset) { index, urlString in
                    Button {
                        selectedPhotoIndex = index
                        showPhotoViewer = true
                    } label: {
                        KidnappingAlertPhotoTile(urlString: urlString, isMain: index == 0)
                    }
                    .buttonStyle(.plain)
                }
            }

            Text("Appuyez sur une photo pour l'agrandir")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(16)
        .background(cardBackground)
    }

    private func infoCard(title: String, systemImage: String?, tint: Color, text: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .foregroundStyle(tint)
                }
                Text(title)
                    .font(.headline)
            }

            Text(text)
                .font(.body)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(cardBackground)
    }

    private var detailedInfoCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Informations détaillées")
                .font(.headline)

            if !alert.message.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Description :")
                        .font(.subheadline.weight(.semibold))
                    Text(alert.message)
                        .font(.body)
                        .foregroundStyle(.primary)
                }
            }

            if let details = alert.details, !details.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Détails supplémentaires :")
                        .font(.subheadline.weight(.semibold))
                    Text(details)
                        .font(.body)
                        .foregroundStyle(.primary)
                }
            }

            if !alert.location.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Lieu :")
                        .font(.subheadline.weight(.semibold))
                    Label(alert.location, systemImage: "mappin.and.ellipse")
                        .font(.body)
                }
            }

            if !alert.timeLastSeen.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Dernière fois vu :")
                        .font(.subheadline.weight(.semibold))
                    Label(alert.timeLastSeen, systemImage: "clock")
                        .font(.body)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(cardBackground)
    }

    private var emergencyContactCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Contact d'urgence", systemImage: "megaphone.fill")
                .font(.headline)
                .foregroundStyle(.red)

            Text(alert.contactInfo)
                .font(.body)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(.systemBackground))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.red, lineWidth: 1)
        )
    }

    private var publicationCard: some View {
        VStack(spacing: 6) {
            Text("Alerte publiée le \(KidnappingAlertFormatting.date(alert.createdAt))")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("Priorité : \(KidnappingAlertFormatting.priorityLabel(alert.priority).uppercased())")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity)
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var cardBackground: some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(Color(.systemBackground))
            .shadow(color: .black.opacity(0.06), radius: 6, y: 2)
    }
}

private struct KidnappingAlertPhotoTile: View {
    let urlString: String
    let isMain: Bool

    var body: some View {
        ZStack(alignment: .topLeading) {
            AsyncImage(url: URL(string: urlString)) { phase in
                switch phase {
                case .success(let image):
                    image
                        .resizable()
                        .scaledToFit()
                        .padding(12)
                case .failure:
                    placeholder
                default:
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(maxWidth: .infinity)
            .aspectRatio(1, contentMode: .fit)
            .background(Color(.secondarySystemGroupedBackground))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

            if isMain {
                Text("Photo principale")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.blue, in: Capsule())
                    .padding(8)
            }
        }
    }

    private var placeholder: some View {
        Image(systemName: "person.crop.square")
            .font(.largeTitle)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct KidnappingAlertPhotoViewer: View {
    let photos: [String]
    @Binding var selectedIndex: Int
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()

                TabView(selection: $selectedIndex) {
                    ForEach(Array(photos.enumerated()), id: \.offset) { index, urlString in
                        AsyncImage(url: URL(string: urlString)) { phase in
                            switch phase {
                            case .success(let image):
                                image
                                    .resizable()
                                    .scaledToFit()
                            case .failure:
                                Image(systemName: "person.crop.square")
                                    .font(.system(size: 48))
                                    .foregroundStyle(.white.opacity(0.7))
                            default:
                                ProgressView()
                                    .tint(.white)
                            }
                        }
                        .tag(index)
                        .padding()
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: photos.count > 1 ? .automatic : .never))
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Fermer") { dismiss() }
                        .foregroundStyle(.white)
                }
                ToolbarItem(placement: .principal) {
                    Text("Photo \(selectedIndex + 1) sur \(photos.count)\(selectedIndex == 0 ? " (principale)" : "")")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.white)
                }
            }
            .toolbarBackground(.hidden, for: .navigationBar)
        }
    }
}
