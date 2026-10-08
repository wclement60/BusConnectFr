import SwiftUI

struct BlogsListView: View {
    private static let accent = Color(red: 236 / 255, green: 72 / 255, blue: 153 / 255)

    @State private var categories: [BlogCategory] = []
    @State private var posts: [BlogPost] = []
    @State private var selectedCategoryId: String?
    @State private var isLoading = true
    @State private var errorMessage: String?

    var body: some View {
        Group {
            if isLoading && posts.isEmpty {
                ProgressView("Chargement…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let errorMessage, posts.isEmpty {
                ContentUnavailableView {
                    Label("Impossible de charger", systemImage: "wifi.exclamationmark")
                } description: {
                    Text(errorMessage)
                } actions: {
                    Button("Réessayer") { Task { await load(force: true) } }
                }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        VStack(alignment: .leading, spacing: 18) {
                            header
                            categoryChips
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 8)
                        .padding(.bottom, 16)

                        if posts.isEmpty {
                            emptyState
                                .padding(.horizontal, 16)
                        } else {
                            LazyVStack(spacing: 14) {
                                ForEach(posts) { post in
                                    NavigationLink {
                                        BlogPostDetailView(post: post)
                                    } label: {
                                        BlogPostCard(post: post)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal, 16)
                        }
                    }
                    .padding(.bottom, 32)
                }
            }
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Blogs")
        .navigationBarTitleDisplayMode(.large)
        .refreshable { await load(force: true) }
        .task { await load(force: false) }
        .trackNativeScreen(NativeAppScreen.blogs.path)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Actualités & coulisses")
                .font(.title2.weight(.bold))
            Text("Articles Bus Connect, focus réseaux et guides.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 4)
    }

    private var categoryChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                categoryChip(title: "Tous", id: nil)
                ForEach(categories) { category in
                    categoryChip(title: category.name, id: category.id)
                }
            }
            .padding(.trailing, 8)
        }
    }

    private func categoryChip(title: String, id: String?) -> some View {
        let selected = selectedCategoryId == id
        return Button {
            guard selectedCategoryId != id else { return }
            selectedCategoryId = id
            Task { await loadPosts() }
        } label: {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .foregroundStyle(selected ? Color.white : Color.primary)
                .background(
                    Capsule(style: .continuous)
                        .fill(selected ? Self.accent : Color(.secondarySystemGroupedBackground))
                )
        }
        .buttonStyle(.plain)
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "newspaper")
                .font(.system(size: 36, weight: .medium))
                .foregroundStyle(Self.accent.opacity(0.8))
            Text("Aucun article pour le moment")
                .font(.headline)
            Text("Revenez bientôt pour découvrir les nouveautés.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 48)
    }

    private func load(force: Bool) async {
        if !force, !posts.isEmpty { return }
        isLoading = posts.isEmpty
        errorMessage = nil
        do {
            async let cats = BlogService.fetchCategories()
            async let list = BlogService.fetchPosts(categoryId: selectedCategoryId)
            categories = try await cats
            posts = try await list
        } catch {
            if posts.isEmpty {
                errorMessage = "Vérifiez votre connexion et réessayez."
            }
        }
        isLoading = false
    }

    private func loadPosts() async {
        errorMessage = nil
        do {
            posts = try await BlogService.fetchPosts(categoryId: selectedCategoryId)
        } catch {
            errorMessage = "Impossible de filtrer les articles."
        }
    }
}

/// Carte liste mobile : couverture pleine largeur, date compacte, sans rail latéral.
private struct BlogPostCard: View {
    let post: BlogPost

    private var dateLabel: String? {
        BlogDateFormatting.long(post.publishedAt ?? post.createdAt)
    }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            cover
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            LinearGradient(
                colors: [.clear, .black.opacity(0.2), .black.opacity(0.78)],
                startPoint: .center,
                endPoint: .bottom
            )

            VStack(alignment: .leading, spacing: 10) {
                Text(post.title)
                    .font(.system(size: 19, weight: .heavy))
                    .foregroundStyle(.white)
                    .lineLimit(3)
                    .multilineTextAlignment(.leading)
                    .shadow(color: .black.opacity(0.35), radius: 3, y: 1)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(alignment: .center, spacing: 8) {
                    if let category = post.category?.name {
                        Text(category)
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.white, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                    }

                    if let dateLabel {
                        Text(dateLabel)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.9))
                            .lineLimit(1)
                    }

                    Spacer(minLength: 0)

                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.white.opacity(0.85))
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 14)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 196)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .shadow(color: .black.opacity(0.08), radius: 8, y: 3)
    }

    @ViewBuilder
    private var cover: some View {
        GeometryReader { geo in
            if let url = post.coverURL {
                AsyncImage(url: url) { phase in
                    switch phase {
                    case .success(let image):
                        image
                            .resizable()
                            .scaledToFill()
                            .frame(width: geo.size.width, height: geo.size.height)
                            .clipped()
                    case .failure:
                        coverPlaceholder
                    case .empty:
                        coverPlaceholder
                            .overlay(ProgressView().tint(.white))
                    @unknown default:
                        coverPlaceholder
                    }
                }
            } else {
                coverPlaceholder
            }
        }
    }

    private var coverPlaceholder: some View {
        Color(red: 0.07, green: 0.11, blue: 0.22)
            .overlay {
                Image(systemName: "photo")
                    .font(.title2)
                    .foregroundStyle(.white.opacity(0.55))
            }
    }
}
