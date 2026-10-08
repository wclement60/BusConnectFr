import SwiftUI

/// Parcours beta : réseau → lignes (`routes.json` Storage) → horaires, sans liste Postgres.
struct StorageNetworkTestView: View {
    var body: some View {
        List {
            Section {
                Text("Réseaux configurés dans `busStoragePilotNetworks`. Lignes et horaires viennent du bucket `bus-data` ; favoris et admin restent Postgres.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Réseaux pilotes") {
                ForEach(Array(Config.busStoragePilotNetworks).sorted(), id: \.self) { networkId in
                    NavigationLink {
                        StorageNetworkTestDetailView(networkId: networkId)
                    } label: {
                        HStack(spacing: 12) {
                            NetworkLogoView(networkId: networkId, size: 36)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(networkId)
                                    .font(.headline)
                                Text("Storage exclusif horaires")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
        }
        .navigationTitle("Test Storage")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Détail réseau

private struct StorageNetworkTestDetailView: View {
    let networkId: String

    @State private var manifest: BusNetworkManifest?
    @State private var manifestError: String?
    @State private var testStopId = ""
    @State private var showStopSchedule = false

    private var syntheticNetwork: BusNetwork {
        BusNetwork.storagePilot(
            networkId: networkId,
            networkName: manifest?.networkName ?? networkId
        )
    }

    var body: some View {
        List {
            Section("Bucket") {
                if let manifest {
                    LabeledContent("Version") {
                        Text(manifest.generatedAt).font(.caption.monospaced())
                    }
                    if let hash = manifest.gtfsHash {
                        LabeledContent("GTFS hash") {
                            Text(hash).font(.caption.monospaced())
                        }
                    }
                    LabeledContent("Arrêts") {
                        Text("\(manifest.stopCount ?? 0)")
                    }
                    LabeledContent("Courses") {
                        Text("\(manifest.tripCount ?? 0)")
                    }
                    Label("Manifest OK", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                } else if let manifestError {
                    Label(manifestError, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                } else {
                    ProgressView("Manifest…")
                }
            }

            Section("Parcours") {
                NavigationLink {
                    StorageTestLinesView(network: syntheticNetwork)
                } label: {
                    Label("Lignes (routes.json)", systemImage: "list.bullet.rectangle")
                }

                NavigationLink {
                    LinesView(network: syntheticNetwork, presentInterstitialOnOpen: false)
                } label: {
                    Label("Comparer — lignes Postgres", systemImage: "arrow.left.arrow.right")
                }
            }

            Section("Horaires arrêt") {
                TextField("stop_id (ex. 6-1316)", text: $testStopId)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("Ouvrir StopScheduleView") {
                    showStopSchedule = true
                }
                .disabled(testStopId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .navigationTitle(networkId)
        .navigationBarTitleDisplayMode(.inline)
        .task { await loadManifest() }
        .navigationDestination(isPresented: $showStopSchedule) {
            StopScheduleView(
                stopId: testStopId.trimmingCharacters(in: .whitespacesAndNewlines),
                stopName: testStopId,
                city: nil,
                networkId: networkId,
                stopLat: nil,
                stopLon: nil
            )
        }
    }

    private func loadManifest() async {
        do {
            manifest = try await BusScheduleService.shared.loadManifest(networkId: networkId)
            manifestError = nil
        } catch {
            manifest = nil
            manifestError = "Manifest introuvable — lance build.js + upload.js"
        }
    }
}

// MARK: - Lignes Storage

private struct StorageTestLinesView: View {
    let network: BusNetwork

    @StateObject private var vm: LinesViewModel
    @ObservedObject private var auth = AuthStore.shared
    @State private var generatedAt: String?
    @State private var selectedRoute: BusRoute?
    @State private var showSelectedRoute = false

    init(network: BusNetwork) {
        self.network = network
        _vm = StateObject(wrappedValue: LinesViewModel(networkId: network.networkId))
    }

    var body: some View {
        Group {
            if vm.isLoading && vm.routes.isEmpty {
                ProgressView("routes.json…")
            } else if let error = vm.error, vm.routes.isEmpty {
                ErrorView(message: error) { Task { await vm.load() } }
            } else {
                List {
                    if !vm.filteredFavoriteRoutes.isEmpty {
                        Section("Mes lignes favorites") {
                            ForEach(vm.filteredFavoriteRoutes) { route in
                                storageRouteRow(route, isFavorite: true)
                            }
                        }
                    }

                    Section(vm.filteredFavoriteRoutes.isEmpty ? "Lignes" : "Autres lignes") {
                        ForEach(vm.filteredOtherRoutes) { route in
                            storageRouteRow(route, isFavorite: false)
                        }
                    }
                }
            }
        }
        .navigationTitle("Lignes Storage")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            if let generatedAt {
                Text("routes.json · \(generatedAt)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .background(.bar)
            }
        }
        .task { await loadContent() }
        .navigationDestination(isPresented: $showSelectedRoute) {
            if let selectedRoute {
                DirectRouteFlowView(route: selectedRoute)
            }
        }
        .onChange(of: showSelectedRoute) { isShowing in
            if !isShowing { selectedRoute = nil }
        }
    }

    private func storageRouteRow(_ route: BusRoute, isFavorite: Bool) -> some View {
        RouteRow(
            route: route,
            isLoading: false,
            isFavorite: isFavorite,
            canFavorite: auth.isAuthenticated,
            onTap: {
                selectedRoute = route
                showSelectedRoute = true
            },
            onFavoriteTap: { Task { _ = await vm.toggleFavorite(route) } }
        )
        .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 12))
    }

    private func loadContent() async {
        if let index = try? await BusScheduleService.shared.loadRoutesIndex(networkId: network.networkId) {
            generatedAt = index.generatedAt
        }
        await vm.load()
    }
}

// MARK: - Helpers

extension BusNetwork {
    static func storagePilot(networkId: String, networkName: String, region: String = "Pilote Storage") -> BusNetwork {
        BusNetwork(
            networkId: networkId,
            networkName: networkName,
            networkDescription: "Réseau beta — horaires via Storage",
            region: region
        )
    }

    init(networkId: String, networkName: String, networkDescription: String?, region: String?, logoUrl: String? = nil) {
        self.networkId = networkId
        self.networkName = networkName
        self.networkDescription = networkDescription
        self.region = region
        self.logoUrl = logoUrl
        self.agencyName = "Storage"
        self.networkType = nil
    }
}

/// Logo réseau (URL distante ou cache App Group).
private struct NetworkLogoView: View {
    let networkId: String
    let size: CGFloat

    var body: some View {
        Group {
            if let url = BusNetwork.logoURL(for: networkId) {
                AsyncImage(url: url) { phase in
                    switch phase {
                    case .success(let image):
                        image.resizable().scaledToFit()
                    default:
                        placeholder
                    }
                }
            } else {
                placeholder
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private var placeholder: some View {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(Color(.tertiarySystemFill))
            .overlay {
                Text(String(networkId.prefix(2)))
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
            }
    }
}
