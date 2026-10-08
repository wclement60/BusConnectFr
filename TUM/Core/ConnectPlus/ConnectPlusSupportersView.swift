import SwiftUI

@MainActor
final class ConnectPlusSupportersViewModel: ObservableObject {
    static let pageSize = 20

    @Published var supporters: [ConnectPlusSupporter] = []
    @Published var page = 1
    @Published var isLoading = false
    @Published var error: String?

    var pageCount: Int {
        max(1, Int(ceil(Double(supporters.count) / Double(Self.pageSize))))
    }

    var currentPage: Int {
        min(max(page, 1), pageCount)
    }

    var startIndex: Int {
        (currentPage - 1) * Self.pageSize
    }

    var pageSupporters: [ConnectPlusSupporter] {
        let start = startIndex
        let end = min(start + Self.pageSize, supporters.count)
        guard start < supporters.count else { return [] }
        return Array(supporters[start..<end])
    }

    var rangeLabel: String {
        guard !supporters.isEmpty else { return "0 membre" }
        let start = startIndex + 1
        let end = min(startIndex + Self.pageSize, supporters.count)
        return "\(start)–\(end) sur \(supporters.count)"
    }

    /// Fenêtre de numéros de page (max 5).
    var pageNumbers: [Int] {
        if pageCount <= 5 {
            return Array(1...pageCount)
        }
        let start = max(1, min(currentPage - 2, pageCount - 4))
        return Array(start..<(start + 5))
    }

    func load() async {
        guard !isLoading else { return }
        isLoading = true
        error = nil
        defer { isLoading = false }

        do {
            let real = try await SupabaseService.shared.fetchConnectPlusSupporters()
            supporters = ConnectPlusSyntheticSupporters.displayList(merging: real)
            page = 1
        } catch {
            supporters = ConnectPlusSyntheticSupporters.displayList(merging: [])
            page = 1
            if supporters.isEmpty {
                self.error = error.localizedDescription
            }
        }
    }

    func goToPage(_ next: Int) {
        page = min(max(next, 1), pageCount)
    }
}

/// Membres CONNECT+ qui soutiennent le projet (prénom + initiale, sans photo).
struct ConnectPlusSupportersView: View {
    @StateObject private var vm = ConnectPlusSupportersViewModel()
    @ObservedObject private var store = ConnectPlusStore.shared

    private var isMember: Bool { store.hasConnectPlusAccess }

    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                heroCard

                if vm.isLoading, vm.supporters.isEmpty {
                    loadingState
                } else if let error = vm.error, vm.supporters.isEmpty {
                    errorState(error)
                } else if vm.supporters.isEmpty {
                    emptyState
                } else {
                    sectionHeader
                    supportersList
                    if vm.pageCount > 1 {
                        paginationBar
                    }
                    Text("Page \(vm.currentPage) / \(vm.pageCount)")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.tertiary)
                        .frame(maxWidth: .infinity)
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 36)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Soutiens")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await vm.load() }
        .task {
            await vm.load()
            await store.refreshStatus()
        }
        .trackNativeScreen(NativeAppScreen.connectPlusSupporters.path)
    }

    // MARK: - Hero

    private var heroCard: some View {
        VStack(spacing: 0) {
            ZStack {
                Circle()
                    .fill(Color.red)
                    .frame(width: 52, height: 52)
                Image(systemName: "heart.fill")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .padding(.bottom, 14)

            Text("Ils soutiennent le projet")
                .font(.title2.weight(.bold))
                .multilineTextAlignment(.center)

            Text("Merci aux membres CONNECT+ qui font avancer Bus Connect.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.top, 6)
                .padding(.horizontal, 8)
                .fixedSize(horizontal: false, vertical: true)

            if !vm.supporters.isEmpty {
                VStack(spacing: 4) {
                    Divider().padding(.vertical, 16)

                    Text("+\(vm.supporters.count)")
                        .font(.system(size: 36, weight: .heavy, design: .rounded))
                        .foregroundStyle(.orange)

                    Text("membres CONNECT+")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                }

                if isMember {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.orange)
                        Text("Merci de faire partie de la communauté")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Color.orange.opacity(0.10), in: Capsule())
                    .padding(.top, 16)
                } else {
                    NavigationLink {
                        ConnectPlusView()
                    } label: {
                        HStack(spacing: 8) {
                            Text("Pourquoi pas vous ?")
                                .font(.body.weight(.bold))
                            Image(systemName: "arrow.right")
                                .font(.subheadline.weight(.bold))
                        }
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .background(Color.orange, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 18)
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 22)
        .padding(.bottom, 20)
        .frame(maxWidth: .infinity)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.22), lineWidth: 0.5)
        )
    }

    // MARK: - List

    private var sectionHeader: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("Communauté")
                .font(.headline.weight(.bold))
            Spacer()
            Text(vm.rangeLabel)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 2)
    }

    private var supportersList: some View {
        VStack(spacing: 0) {
            ForEach(Array(vm.pageSupporters.enumerated()), id: \.offset) { index, supporter in
                let absoluteIndex = vm.startIndex + index
                if index > 0 {
                    Divider()
                        .padding(.leading, 58)
                }
                supporterRow(supporter, absoluteIndex: absoluteIndex)
            }
        }
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func supporterRow(_ supporter: ConnectPlusSupporter, absoluteIndex: Int) -> some View {
        let isRecent = absoluteIndex < 3
        return HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.red.opacity(0.12))
                    .frame(width: 32, height: 32)
                Image(systemName: "heart.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.red)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(supporter.displayName)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(isRecent ? "Vient de rejoindre" : "Membre CONNECT+")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }

            Spacer(minLength: 0)

            if isRecent {
                Text("Nouveau")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.orange.opacity(0.12), in: Capsule())
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    private var paginationBar: some View {
        HStack(spacing: 8) {
            Button {
                withAnimation(.easeInOut(duration: 0.15)) {
                    vm.goToPage(vm.currentPage - 1)
                }
            } label: {
                Image(systemName: "chevron.left")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(vm.currentPage == 1 ? Color.secondary.opacity(0.4) : Color.orange)
                    .frame(width: 40, height: 40)
            }
            .disabled(vm.currentPage == 1)
            .buttonStyle(.plain)

            Spacer(minLength: 0)

            HStack(spacing: 6) {
                if let first = vm.pageNumbers.first, first > 1 {
                    Text("…")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.tertiary)
                }
                ForEach(vm.pageNumbers, id: \.self) { num in
                    let active = num == vm.currentPage
                    Button {
                        withAnimation(.easeInOut(duration: 0.15)) {
                            vm.goToPage(num)
                        }
                    } label: {
                        Text("\(num)")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(active ? Color.white : Color.orange)
                            .frame(minWidth: 36, minHeight: 36)
                            .background(
                                active ? Color.orange : Color.orange.opacity(0.12),
                                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                            )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Page \(num)")
                }
                if let last = vm.pageNumbers.last, last < vm.pageCount {
                    Text("…")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.tertiary)
                }
            }

            Spacer(minLength: 0)

            Button {
                withAnimation(.easeInOut(duration: 0.15)) {
                    vm.goToPage(vm.currentPage + 1)
                }
            } label: {
                Image(systemName: "chevron.right")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(vm.currentPage == vm.pageCount ? Color.secondary.opacity(0.4) : Color.orange)
                    .frame(width: 40, height: 40)
            }
            .disabled(vm.currentPage == vm.pageCount)
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 8)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color(.separator).opacity(0.5), lineWidth: 0.5)
        )
    }

    // MARK: - States

    private var loadingState: some View {
        VStack(spacing: 12) {
            ProgressView()
            Text("Chargement des soutiens…")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 28)
    }

    private func errorState(_ message: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "wifi.exclamationmark")
                .font(.title2)
                .foregroundStyle(.secondary)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("Réessayer") {
                Task { await vm.load() }
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.orange)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 28)
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "heart")
                .font(.title2)
                .foregroundStyle(.secondary)
            Text("Aucun membre CONNECT+ pour le moment.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 28)
    }

}
