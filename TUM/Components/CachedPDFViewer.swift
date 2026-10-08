import SwiftUI
import PDFKit

/// Item pour ouvrir un PDF distant (mis en cache localement avant affichage).
struct PDFSheetItem: Identifiable, Equatable {
    let id = UUID()
    let url: URL
    var title: String? = nil
}

/// Item pour ouvrir une image distante dans l'app (sans Safari).
struct ImageSheetItem: Identifiable, Equatable {
    let id = UUID()
    let url: URL
}

/// Visionneuse PDF native avec cache disque — bien plus rapide que Safari sur les gros fichiers,
/// surtout lors d'une réouverture ou d'un préchargement.
struct CachedPDFViewer: View {
    let remoteURL: URL
    var title: String? = nil

    @Environment(\.dismiss) private var dismiss
    @StateObject private var loader = CachedPDFLoader()

    var body: some View {
        VStack(spacing: 0) {
            DocumentViewerTopBar(
                title: title,
                onClose: { dismiss() },
                shareItem: loader.localURL
            )

            Divider()

            Group {
                if let document = loader.document {
                    PDFKitRepresentable(document: document)
                } else if loader.isLoading {
                    loadingView
                } else if let error = loader.error {
                    errorView(error)
                } else {
                    loadingView
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color(.systemBackground))
        .task(id: remoteURL) {
            await loader.load(remoteURL: remoteURL)
        }
    }

    private var loadingView: some View {
        VStack(spacing: 14) {
            ProgressView()
                .controlSize(.large)
            Text(loader.statusMessage)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func errorView(_ message: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 32, weight: .semibold))
                .foregroundStyle(.orange)
            Text("Impossible d'ouvrir le PDF")
                .font(.headline)
            Text(message)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
            Button {
                Task { await loader.load(remoteURL: remoteURL) }
            } label: {
                Label("Réessayer", systemImage: "arrow.clockwise")
                    .font(.subheadline.weight(.semibold))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }
}

/// Visionneuse image native (évite Safari qui affiche le domaine Supabase en titre).
struct RemoteImageViewer: View {
    let remoteURL: URL

    @Environment(\.dismiss) private var dismiss
    @State private var image: UIImage?
    @State private var isLoading = true
    @State private var errorMessage: String?

    var body: some View {
        VStack(spacing: 0) {
            DocumentViewerTopBar(
                title: nil,
                onClose: { dismiss() },
                shareItem: image != nil ? remoteURL : nil
            )

            Divider()

            Group {
                if let image {
                    GeometryReader { geo in
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFit()
                            .frame(width: geo.size.width, height: geo.size.height)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                } else if isLoading {
                    ProgressView("Chargement…")
                } else {
                    VStack(spacing: 12) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 28, weight: .semibold))
                            .foregroundStyle(.orange)
                        Text(errorMessage ?? "Impossible d'afficher l'image")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 24)
                        Button("Réessayer") {
                            Task { await load() }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color(.systemBackground))
        .task(id: remoteURL) {
            await load()
        }
    }

    private func load() async {
        isLoading = true
        errorMessage = nil
        image = nil
        defer { isLoading = false }

        do {
            let (data, response) = try await URLSession.shared.data(from: remoteURL)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                throw URLError(.badServerResponse)
            }
            guard let loaded = UIImage(data: data) else {
                throw URLError(.cannotDecodeContentData)
            }
            image = loaded
        } catch {
            if !(error is CancellationError) {
                errorMessage = error.localizedDescription
            }
        }
    }
}

// MARK: - Barre d'outils commune (sans titre URL)

private struct DocumentViewerTopBar: View {
    var title: String?
    let onClose: () -> Void
    let shareItem: URL?

    var body: some View {
        HStack(spacing: 12) {
            Button("Fermer", action: onClose)
                .font(.body)

            if let title, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity)
            } else {
                Spacer(minLength: 0)
            }

            if let shareItem {
                ShareLink(item: shareItem) {
                    Image(systemName: "square.and.arrow.up")
                        .font(.body.weight(.semibold))
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color(.systemBackground))
    }
}

// MARK: - Loader

@MainActor
final class CachedPDFLoader: ObservableObject {
    @Published private(set) var document: PDFDocument?
    @Published private(set) var localURL: URL?
    @Published private(set) var isLoading = false
    @Published private(set) var error: String?
    @Published private(set) var statusMessage = "Chargement…"

    func load(remoteURL: URL) async {
        guard !isLoading else { return }
        isLoading = true
        error = nil
        document = nil
        localURL = nil

        if CitywayPDFCache.shared.isCached(remoteURL) {
            statusMessage = "Ouverture…"
        } else {
            statusMessage = "Téléchargement du PDF…"
        }

        do {
            let fileURL = try await CitywayPDFCache.shared.fetch(remoteURL)
            localURL = fileURL

            guard let pdf = PDFDocument(url: fileURL) else {
                throw CitywayPDFCacheError.invalidPDF
            }
            document = pdf
        } catch {
            if !(error is CancellationError) {
                self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
        }

        isLoading = false
    }
}

// MARK: - PDFKit

private struct PDFKitRepresentable: UIViewRepresentable {
    let document: PDFDocument

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.usePageViewController(true, withViewOptions: nil)
        view.backgroundColor = .systemBackground
        view.document = document
        return view
    }

    func updateUIView(_ pdfView: PDFView, context: Context) {
        if pdfView.document !== document {
            pdfView.document = document
        }
    }
}
