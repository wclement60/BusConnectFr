import LinkPresentation
import SwiftUI
import UIKit

enum BlogShareLinks {
    static func articleURL(slug: String) -> URL {
        URL(string: "https://www.busconnect.fr/blog/\(slug)")!
    }

    static func facebookSharerWeb(url: URL) -> URL {
        var comps = URLComponents(string: "https://www.facebook.com/sharer/sharer.php")!
        comps.queryItems = [URLQueryItem(name: "u", value: url.absoluteString)]
        return comps.url!
    }

    static func x(url: URL, text: String) -> URL {
        var comps = URLComponents(string: "https://twitter.com/intent/tweet")!
        comps.queryItems = [
            URLQueryItem(name: "url", value: url.absoluteString),
            URLQueryItem(name: "text", value: text),
        ]
        return comps.url!
    }

    static func linkedIn(url: URL) -> URL {
        var comps = URLComponents(string: "https://www.linkedin.com/sharing/share-offsite/")!
        comps.queryItems = [URLQueryItem(name: "url", value: url.absoluteString)]
        return comps.url!
    }

    static func whatsApp(text: String) -> URL {
        var comps = URLComponents(string: "https://wa.me/")!
        comps.queryItems = [URLQueryItem(name: "text", value: text)]
        return comps.url!
    }
}

/// Item de partage avec aperçu couverture (Messages / Facebook share extension).
final class BlogShareActivityItem: NSObject, UIActivityItemSource {
    let url: URL
    let title: String
    let coverImage: UIImage?

    init(url: URL, title: String, coverImage: UIImage?) {
        self.url = url
        self.title = title
        self.coverImage = coverImage
    }

    func activityViewControllerPlaceholderItem(_ activityViewController: UIActivityViewController) -> Any {
        url
    }

    func activityViewController(
        _ activityViewController: UIActivityViewController,
        itemForActivityType activityType: UIActivity.ActivityType?
    ) -> Any? {
        // Lien seul → Facebook publie une carte (titre + couverture OG), pas une photo brute.
        url
    }

    func activityViewControllerLinkMetadata(_ activityViewController: UIActivityViewController) -> LPLinkMetadata? {
        let meta = LPLinkMetadata()
        meta.originalURL = url
        meta.url = url
        meta.title = title
        if let coverImage {
            meta.imageProvider = NSItemProvider(object: coverImage)
            meta.iconProvider = NSItemProvider(object: coverImage)
        }
        return meta
    }

    func activityViewController(
        _ activityViewController: UIActivityViewController,
        subjectForActivityType activityType: UIActivity.ActivityType?
    ) -> String {
        title
    }
}

struct BlogShareBar: View {
    let post: BlogPost

    @State private var showShareSheet = false
    @State private var shareItems: [Any] = []
    @State private var isPreparingShare = false
    @State private var copied = false
    @State private var safariShare: SafariURL?

    private var articleURL: URL { BlogShareLinks.articleURL(slug: post.slug) }

    private var shareBody: String {
        let excerpt = (post.excerpt ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let title = post.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if excerpt.isEmpty { return title }
        if excerpt.lowercased().hasPrefix(title.lowercased()) { return title }
        return "\(title)\n\n\(excerpt)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Partager")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    sharePill(
                        title: "Partager",
                        systemImage: "square.and.arrow.up",
                        tint: Color(red: 0.07, green: 0.11, blue: 0.22)
                    ) {
                        Task { await presentNativeShare() }
                    }

                    socialCircle(
                        fill: Color(red: 24 / 255, green: 119 / 255, blue: 242 / 255),
                        label: "Facebook"
                    ) {
                        Group {
                            if isPreparingShare {
                                ProgressView()
                                    .tint(.white)
                            } else {
                                Image("icon-facebook-white")
                                    .resizable()
                                    .scaledToFit()
                                    .frame(width: 18, height: 18)
                            }
                        }
                    } action: {
                        Task { await presentFacebookShare() }
                    }
                    .disabled(isPreparingShare)

                    socialCircle(fill: .black, label: "X") {
                        Text("𝕏")
                            .font(.system(size: 16, weight: .heavy))
                            .foregroundStyle(.white)
                    } action: {
                        let text = shareBody.count > 180 ? String(shareBody.prefix(180)) : shareBody
                        openInSafari(BlogShareLinks.x(url: articleURL, text: text))
                    }

                    socialCircle(fill: Color(red: 10 / 255, green: 102 / 255, blue: 194 / 255), label: "LinkedIn") {
                        Text("in")
                            .font(.system(size: 14, weight: .heavy))
                            .foregroundStyle(.white)
                    } action: {
                        openInSafari(BlogShareLinks.linkedIn(url: articleURL))
                    }

                    socialCircle(fill: Color(red: 37 / 255, green: 211 / 255, blue: 102 / 255), label: "WhatsApp") {
                        Text("WA")
                            .font(.system(size: 11, weight: .heavy))
                            .foregroundStyle(.white)
                    } action: {
                        open(BlogShareLinks.whatsApp(text: "\(shareBody)\n\n\(articleURL.absoluteString)"))
                    }

                    sharePill(
                        title: copied ? "Copié" : "Copier",
                        systemImage: copied ? "checkmark" : "link",
                        tint: Color(.secondarySystemFill),
                        foreground: .primary
                    ) {
                        UIPasteboard.general.string = "\(shareBody)\n\n\(articleURL.absoluteString)"
                        copied = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { copied = false }
                    }
                }
            }
        }
        .sheet(isPresented: $showShareSheet) {
            ShareSheet(items: shareItems)
        }
        .sheet(item: $safariShare) { item in
            SafariSheet(url: item.url)
                .ignoresSafeArea()
        }
    }

    private func sharePill(
        title: String,
        systemImage: String,
        tint: Color,
        foreground: Color = .white,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if isPreparingShare, systemImage == "square.and.arrow.up" {
                    ProgressView().tint(foreground)
                } else {
                    Image(systemName: systemImage)
                        .font(.system(size: 14, weight: .semibold))
                }
                Text(title)
                    .font(.subheadline.weight(.semibold))
            }
            .foregroundStyle(foreground)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(Capsule(style: .continuous).fill(tint))
        }
        .buttonStyle(.plain)
        .disabled(isPreparingShare && systemImage == "square.and.arrow.up")
    }

    private func socialCircle<Content: View>(
        fill: Color,
        label: String,
        @ViewBuilder content: () -> Content,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            ZStack {
                Circle().fill(fill).frame(width: 40, height: 40)
                content()
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Partager sur \(label)")
    }

    private func open(_ url: URL) {
        Task { await UIApplication.shared.open(url) }
    }

    private func openInSafari(_ url: URL) {
        safariShare = SafariURL(url: url)
    }

    /// Facebook a retiré les deep links `fb://` vers le composeur (ça ouvre l’accueil).
    /// Seule voie supportée : feuille iOS → Facebook = vrai composeur + lien + bannière OG.
    @MainActor
    private func presentFacebookShare() async {
        guard !isPreparingShare else { return }
        isPreparingShare = true
        defer { isPreparingShare = false }

        let cover = await loadCoverImage()
        let item = BlogShareActivityItem(url: articleURL, title: post.title, coverImage: cover)
        // Pas d’UIImage séparée : sinon Facebook poste une photo au lieu de la carte lien.
        shareItems = [item, shareBody]
        showShareSheet = true
    }

    @MainActor
    private func presentNativeShare() async {
        guard !isPreparingShare else { return }
        isPreparingShare = true
        defer { isPreparingShare = false }

        let cover = await loadCoverImage()
        let item = BlogShareActivityItem(url: articleURL, title: post.title, coverImage: cover)
        var items: [Any] = [item, shareBody]
        if let cover { items.append(cover) }
        shareItems = items
        showShareSheet = true
    }

    private func loadCoverImage() async -> UIImage? {
        let candidates = [
            URL(string: "https://www.busconnect.fr/api/blog/og-image/\(post.slug)"),
            post.coverURL,
        ].compactMap { $0 }

        for url in candidates {
            do {
                let (data, response) = try await URLSession.shared.data(from: url)
                if let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
                   let image = UIImage(data: data) {
                    return image
                }
            } catch {
                continue
            }
        }
        return nil
    }
}
