import SwiftUI

/// Popup d'information avec bouton « Compris ! » (équivalent React `InfoModal.js`).
struct InfoModalOverlay: View {
    let networkId: String

    @State private var modals: [InfoModal] = []
    @State private var currentIndex = 0
    @State private var isVisible = false
    @State private var isMounted = false
    @State private var highlightButton = false
    @State private var loadedNetworkId: String?

    var body: some View {
        Group {
            if isVisible, currentIndex < modals.count {
                modalContent
            }
        }
        .task(id: networkId) {
            guard loadedNetworkId != networkId else { return }
            await loadModals()
        }
    }

    @ViewBuilder
    private var modalContent: some View {
        let modal = modals[currentIndex]
        let style = InfoModalColorStyle.resolve(modal.modalColor)
        let icon = InfoModalIconType.resolve(modal.iconType)
        let hasMore = currentIndex < modals.count - 1

        ZStack {
            Color.black.opacity(isMounted ? 0.5 : 0)
                .ignoresSafeArea()
                .onTapGesture { pulseButton() }

            modalCard(modal: modal, style: style, icon: icon, hasMore: hasMore)
                .scaleEffect(isMounted ? 1 : 0.95)
                .opacity(isMounted ? 1 : 0)
                .padding(24)
        }
        .id("\(modal.id)-\(modal.modalColor)")
        .zIndex(9999)
        .animation(.easeOut(duration: 0.3), value: isMounted)
        .animation(.easeInOut(duration: 0.25), value: currentIndex)
    }

    /// Carte avec dégradé en fond (comme `bg-gradient-to-r` sur la div React).
    private func modalCard(
        modal: InfoModal,
        style: InfoModalColorStyle,
        icon: InfoModalIconType,
        hasMore: Bool
    ) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(style.gradient)

            VStack(spacing: 0) {
                modalHeader(modal: modal, icon: icon)
                modalMessage(modal.description)
                modalActionButton(style: style, hasMore: hasMore)
                if modals.count > 1 {
                    modalPagination
                }
            }
        }
        .frame(maxWidth: 400)
        .fixedSize(horizontal: false, vertical: true)
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .shadow(color: .black.opacity(0.25), radius: 24, y: 12)
    }

    private func modalHeader(modal: InfoModal, icon: InfoModalIconType) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: icon.systemImage)
                .font(.title2)
                .foregroundStyle(.white)
            if let title = modal.title, !title.isEmpty {
                Text(title)
                    .font(.title3.bold())
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Button {
                Task { await advanceOrClose() }
            } label: {
                Image(systemName: "xmark")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.9))
                    .padding(8)
                    .background(.white.opacity(0.15), in: Circle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 20)
        .padding(.top, 20)
        .padding(.bottom, 12)
    }

    private func modalMessage(_ text: String) -> some View {
        Text(text)
            .font(.subheadline)
            .foregroundStyle(.white.opacity(0.92))
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 20)
            .padding(.bottom, 20)
    }

    private func modalActionButton(style: InfoModalColorStyle, hasMore: Bool) -> some View {
        Button {
            Task { await advanceOrClose() }
        } label: {
            Text(hasMore ? "Suivant" : "Compris !")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(style.buttonTextColor)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .background(Color.white, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .scaleEffect(highlightButton ? 1.03 : 1)
                .shadow(color: highlightButton ? .white.opacity(0.5) : .clear, radius: 8)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 20)
        .padding(.bottom, modals.count > 1 ? 12 : 20)
        .animation(.easeInOut(duration: 0.25), value: highlightButton)
    }

    private var modalPagination: some View {
        HStack(spacing: 8) {
            ForEach(modals.indices, id: \.self) { index in
                Button {
                    guard index != currentIndex else { return }
                    Task { await goTo(index: index) }
                } label: {
                    Capsule()
                        .fill(index == currentIndex ? Color.white : Color.white.opacity(0.35))
                        .frame(width: index == currentIndex ? 24 : 8, height: 8)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.bottom, 16)
    }

    @MainActor
    private func loadModals() async {
        let loaded = await InfoModalsService.modalsToDisplay(networkId: networkId)
        guard !Task.isCancelled else { return }
        loadedNetworkId = networkId
        guard !loaded.isEmpty else {
            isVisible = false
            isMounted = false
            modals = []
            return
        }
        modals = loaded
        currentIndex = 0
        isVisible = true
        isMounted = false
        try? await Task.sleep(nanoseconds: 50_000_000)
        withAnimation { isMounted = true }
    }

    private func advanceOrClose() async {
        let modal = modals[currentIndex]
        await InfoModalsService.recordView(modalId: modal.id)

        if currentIndex < modals.count - 1 {
            withAnimation {
                currentIndex += 1
                highlightButton = false
            }
        } else {
            withAnimation { isMounted = false }
            try? await Task.sleep(nanoseconds: 300_000_000)
            isVisible = false
            modals = []
            currentIndex = 0
        }
    }

    private func goTo(index: Int) async {
        let modal = modals[currentIndex]
        await InfoModalsService.recordView(modalId: modal.id)
        withAnimation {
            currentIndex = index
            highlightButton = false
        }
    }

    private func pulseButton() {
        highlightButton = true
        Task {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            highlightButton = false
        }
    }
}

// MARK: - Cityway Server R (temps réel)

enum CitywayServerRRealtimeModalStore {
    private static let campaignVersion = 5

    /// `network_id` ciblés (Cityway Server R).
    private static let targetNetworkIds: Set<String> = [
        "TOHM",
        "AXO",
        "LEBUS",
        "TOC",
        "60IM",
        "PAS",
        "LELIBELLULE",
        "TUS",
        "tussenlis", // TUS en BDD
        "TRIO1",
        "RIO4",
        "KO2",
        "TRIO 3",
        "AIREMOB",
        "HOPLA",
        "60OM",
        "01-COROBVS",
        "CAP",
        "MOBI",
        "SABLONSBUS",
    ]

    private static func key(for networkId: String) -> String {
        let normalized = SupabaseService.normalizedNetworkId(networkId)
        return "hasSeenCitywayServerRRealtimeModal.v\(campaignVersion).\(normalized)"
    }

    static func isTargetNetwork(_ networkId: String) -> Bool {
        let raw = networkId.trimmingCharacters(in: .whitespacesAndNewlines)
        let canonical = SupabaseService.normalizedNetworkId(raw)
        return targetNetworkIds.contains(where: {
            SupabaseService.networkIdsMatch($0, raw)
                || SupabaseService.networkIdsMatch($0, canonical)
                || $0.caseInsensitiveCompare(raw) == .orderedSame
                || $0.caseInsensitiveCompare(canonical) == .orderedSame
        })
    }

    static func shouldShow(networkId: String) -> Bool {
        guard isTargetNetwork(networkId) else { return false }
        return !UserDefaults.standard.bool(forKey: key(for: networkId))
    }

    static func markSeen(networkId: String) {
        UserDefaults.standard.set(true, forKey: key(for: networkId))
    }

    #if DEBUG
    static func resetForTesting(networkId: String) {
        UserDefaults.standard.removeObject(forKey: key(for: networkId))
    }
    #endif
}
