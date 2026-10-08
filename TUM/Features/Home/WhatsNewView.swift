import SwiftUI

/// Fenêtre « Nouveautés » — flat, sobre, minimaliste.
struct WhatsNewOverlay: View {
    @Binding var isPresented: Bool
    /// Si true, on ne marque pas la version comme vue (réouverture manuelle).
    var isManualPresentation: Bool = false

    @State private var isMounted = false
    @State private var selectedVersion: String

    init(isPresented: Binding<Bool>, isManualPresentation: Bool = false) {
        _isPresented = isPresented
        self.isManualPresentation = isManualPresentation
        let initial = WhatsNewCatalog.releaseMatchingInstalledVersion()?.version
            ?? WhatsNewCatalog.latest?.version
            ?? AppVersion.display
        _selectedVersion = State(initialValue: initial)
    }

    private var selectedRelease: WhatsNewRelease? {
        WhatsNewCatalog.release(for: selectedVersion) ?? WhatsNewCatalog.latest
    }

    var body: some View {
        ZStack {
            Color.black.opacity(isMounted ? 0.4 : 0)
                .ignoresSafeArea()
                .onTapGesture { dismiss() }

            card
                .opacity(isMounted ? 1 : 0)
                .offset(y: isMounted ? 0 : 12)
                .padding(.horizontal, 24)
        }
        .zIndex(52)
        .animation(.easeOut(duration: 0.2), value: isMounted)
        .onAppear {
            isMounted = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) {
                withAnimation { isMounted = true }
            }
        }
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            if WhatsNewCatalog.releases.count > 1 {
                versionPicker
                Divider()
            }
            if let release = selectedRelease, !release.items.isEmpty {
                itemsSection
                Divider()
            }
            actionsSection
        }
        .frame(maxWidth: 360)
        .background(Color(.systemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color(.separator).opacity(0.45), lineWidth: 0.5)
        )
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Nouveautés")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(.primary)

                Text("Version \(selectedRelease?.version ?? AppVersion.display)")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)

                if let headline = selectedRelease?.headline {
                    Text(headline)
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 4)
                }
            }

            Spacer(minLength: 8)

            Button(action: dismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)
                    .background(Color(.tertiarySystemFill), in: Circle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 18)
        .padding(.top, 18)
        .padding(.bottom, 14)
    }

    private var versionPicker: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(WhatsNewCatalog.releases) { release in
                    let selected = release.version == selectedVersion
                    Button {
                        selectedVersion = release.version
                    } label: {
                        Text("v\(release.version)")
                            .font(.system(size: 12, weight: selected ? .semibold : .medium))
                            .foregroundStyle(selected ? Color(.systemBackground) : .secondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(
                                selected ? Color.primary : Color(.tertiarySystemFill),
                                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
        }
    }

    private var itemsSection: some View {
        Group {
            if let release = selectedRelease {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(release.items.enumerated()), id: \.element.id) { index, item in
                            HStack(alignment: .top, spacing: 12) {
                                Image(systemName: item.icon)
                                    .font(.system(size: 15, weight: .medium))
                                    .foregroundStyle(.primary)
                                    .frame(width: 22, alignment: .center)
                                    .padding(.top, 1)

                                VStack(alignment: .leading, spacing: 3) {
                                    Text(item.title)
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundStyle(.primary)
                                    Text(item.detail)
                                        .font(.system(size: 12))
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .padding(.horizontal, 18)
                            .padding(.vertical, 12)

                            if index < release.items.count - 1 {
                                Divider()
                                    .padding(.leading, 52)
                            }
                        }
                    }
                }
                .frame(maxHeight: 340)
                .id(release.version)
            }
        }
    }

    private var actionsSection: some View {
        Button(action: dismiss) {
            Text(selectedRelease?.items.isEmpty == true ? "Découvrir" : "Continuer")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Color(.systemBackground))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 13)
                .background(Color.primary, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .padding(16)
    }

    private func dismiss() {
        if !isManualPresentation {
            WhatsNewStore.markSeen()
        }
        withAnimation { isMounted = false }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            isPresented = false
        }
    }
}
