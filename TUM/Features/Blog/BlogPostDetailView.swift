import SwiftUI
import UIKit

struct BlogPostDetailView: View {
    private static let accent = Color(red: 236 / 255, green: 72 / 255, blue: 153 / 255)

    let initialPost: BlogPost

    @ObservedObject private var auth = AuthStore.shared
    @ObservedObject private var admin = AdminPermissionsStore.shared

    @State private var post: BlogPost
    @State private var comments: [BlogComment] = []
    @State private var isLoadingComments = false
    @State private var commentDraft = ""
    @State private var isPostingComment = false
    @State private var commentError: String?
    @State private var showAuthForComment = false
    @State private var showAuthViewForComment = false
    @State private var commentPendingDelete: BlogComment?
    @State private var isDeletingComment = false
    @State private var htmlHeight: CGFloat = 120
    @State private var imageSheetURL: BlogIdentifiedURL?
    @State private var coverImageURL: BlogIdentifiedURL?
    @State private var displayedViewCount: Int
    @FocusState private var isCommentFieldFocused: Bool
    @Environment(\.colorScheme) private var colorScheme

    init(post: BlogPost) {
        self.initialPost = post
        _post = State(initialValue: post)
        _displayedViewCount = State(initialValue: max(0, post.viewCount))
    }

    private var canModerateComments: Bool {
        admin.hasAdminAccess
    }

    private func canDeleteComment(_ comment: BlogComment) -> Bool {
        if canModerateComments { return true }
        guard let userId = auth.currentUser?.id else { return false }
        return comment.userId == userId
    }

    var body: some View {
        GeometryReader { geo in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 0) {
                    coverHero(width: geo.size.width)

                    VStack(alignment: .leading, spacing: 20) {
                        metaBlock
                        BlogShareBar(post: post)
                        articleBody(width: max(0, geo.size.width - 32))
                        commentsSection
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 20)
                    .padding(.bottom, 40)
                }
                .frame(width: geo.size.width, alignment: .leading)
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Article")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $imageSheetURL) { item in
            RemoteImageViewer(remoteURL: item.url)
        }
        .sheet(item: $coverImageURL) { item in
            RemoteImageViewer(remoteURL: item.url)
        }
        .sheet(isPresented: $showAuthViewForComment) {
            NavigationStack { AuthView() }
                .rgpdBannerOverlay()
        }
        .authRequiredAlert(
            isPresented: $showAuthForComment,
            message: "Connectez-vous pour commenter cet article.",
            onSignIn: { showAuthViewForComment = true },
            onRegister: { showAuthViewForComment = true }
        )
        .alert("Supprimer ce commentaire ?", isPresented: Binding(
            get: { commentPendingDelete != nil },
            set: { if !$0 { commentPendingDelete = nil } }
        )) {
            Button("Supprimer", role: .destructive) {
                if let comment = commentPendingDelete {
                    Task { await deleteComment(comment) }
                }
            }
            Button("Annuler", role: .cancel) {
                commentPendingDelete = nil
            }
        } message: {
            Text(canModerateComments && commentPendingDelete?.userId != auth.currentUser?.id
                   ? "Suppression admin — cette action est définitive."
                   : "Cette action est définitive.")
        }
        .task(id: initialPost.id) {
            htmlHeight = 120
            displayedViewCount = max(0, initialPost.viewCount)
            await refreshDetail()
            if let next = await BlogService.recordView(postId: post.id) {
                displayedViewCount = next
            } else {
                displayedViewCount = max(displayedViewCount, post.viewCount)
            }
            await loadComments()
        }
        .task(id: auth.currentUser?.id) {
            guard let userId = auth.currentUser?.id else { return }
            await admin.load(userId: userId, modtools: auth.profile?.modtools)
        }
        .onChange(of: auth.isAuthenticated) { _, isAuth in
            if isAuth { commentError = nil }
        }
        .trackNativeScreen(NativeAppScreen.blogPost(slug: post.slug))
    }

    // MARK: - Sections

    @ViewBuilder
    private func coverHero(width: CGFloat) -> some View {
        let height: CGFloat = 320
        Button {
            if let url = post.coverURL {
                coverImageURL = BlogIdentifiedURL(url: url)
            }
        } label: {
            ZStack(alignment: .bottomLeading) {
                Group {
                    if let url = post.coverURL {
                        AsyncImage(url: url) { phase in
                            switch phase {
                            case .success(let image):
                                image
                                    .resizable()
                                    .scaledToFill()
                                    .frame(width: width, height: height)
                                    .clipped()
                            case .failure:
                                coverPlaceholder(width: width, height: height)
                            case .empty:
                                coverPlaceholder(width: width, height: height)
                                    .overlay(ProgressView().tint(.white))
                            @unknown default:
                                coverPlaceholder(width: width, height: height)
                            }
                        }
                    } else {
                        coverPlaceholder(width: width, height: height)
                    }
                }
                .frame(width: width, height: height)
                .clipped()

                LinearGradient(
                    colors: [.clear, .black.opacity(0.3), .black.opacity(0.78)],
                    startPoint: .top,
                    endPoint: .bottom
                )

                VStack(alignment: .leading, spacing: 12) {
                    Text(post.title)
                        .font(.system(size: 32, weight: .heavy))
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.3), radius: 3, y: 1)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    if let category = post.category?.name {
                        Text(category)
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(Color.white)
                    }
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(width: width, height: height)
            .clipped()
        }
        .buttonStyle(.plain)
    }

    private func coverPlaceholder(width: CGFloat, height: CGFloat) -> some View {
        Color(red: 0.07, green: 0.11, blue: 0.22)
            .frame(width: width, height: height)
            .overlay {
                Image(systemName: "photo")
                    .font(.title2)
                    .foregroundStyle(.white.opacity(0.55))
            }
    }

    private var metaBlock: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                if let date = BlogDateFormatting.long(post.publishedAt ?? post.createdAt) {
                    Text(date)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if displayedViewCount > 0 {
                    Label("\(displayedViewCount)", systemImage: "eye")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .labelStyle(.titleAndIcon)
                        .lineLimit(1)
                }
                if let reading = post.readingTimeLabel {
                    Text("· \(reading)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            if let network = post.networkName, !network.isEmpty {
                Label(network, systemImage: "bus")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .zIndex(1)
    }

    private func articleBody(width: CGFloat) -> some View {
        let contentWidth = max(0, width)
        return VStack(alignment: .leading, spacing: 0) {
            let raw = (post.content ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let withoutCover = BlogHTML.strippingLeadingCover(from: raw, coverURL: post.coverImageUrl)
            let html = BlogHTML.strippingLeadingTitle(from: withoutCover, title: post.title)
            if html.isEmpty {
                Text("Contenu indisponible.")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .italic()
                    .padding(20)
            } else {
                BlogHTMLView(
                    html: html,
                    isDark: colorScheme == .dark,
                    contentHeight: $htmlHeight,
                    onImageTap: { url in
                        imageSheetURL = BlogIdentifiedURL(url: url)
                    }
                )
                .frame(width: max(0, contentWidth - 32), height: htmlHeight, alignment: .topLeading)
                .clipped()
                .padding(.horizontal, 16)
                .padding(.vertical, 18)
            }
        }
        .frame(width: contentWidth, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color(.secondarySystemGroupedBackground))
                .shadow(color: .black.opacity(0.05), radius: 10, y: 3)
        )
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private var commentsSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Rectangle().fill(Color(.separator)).frame(height: 0.5)
                Text("Commentaires (\(comments.count))")
                    .font(.system(size: 12, weight: .bold))
                    .tracking(0.5)
                    .foregroundStyle(Color(.secondaryLabel))
                    .textCase(.uppercase)
                    .fixedSize()
                Rectangle().fill(Color(.separator)).frame(height: 0.5)
            }

            if isLoadingComments && comments.isEmpty {
                HStack {
                    Spacer()
                    ProgressView()
                    Spacer()
                }
                .padding(.vertical, 12)
            } else if comments.isEmpty {
                Text("Aucun commentaire pour le moment. Soyez le premier !")
                    .font(.system(size: 14))
                    .foregroundStyle(Color(.secondaryLabel))
            } else {
                VStack(spacing: 12) {
                    ForEach(comments) { comment in
                        BlogCommentRow(
                            comment: comment,
                            canDelete: canDeleteComment(comment),
                            onDelete: { commentPendingDelete = comment }
                        )
                    }
                }
            }

            commentComposer

            if let commentError {
                Text(commentError)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color(.secondarySystemGroupedBackground))
                .shadow(color: .black.opacity(0.05), radius: 10, y: 3)
        )
    }

    @ViewBuilder
    private var commentComposer: some View {
        if auth.isAuthenticated {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    BlogCommentAvatar(
                        image: auth.cachedAvatar,
                        url: auth.profile?.avatarURL,
                        initials: auth.profile?.initials ?? "?",
                        size: 36
                    )
                    VStack(alignment: .leading, spacing: 2) {
                        Text(auth.profile?.publicDisplayName ?? "Vous")
                            .font(.system(size: 14, weight: .semibold))
                        Text("Votre commentaire est public")
                            .font(.system(size: 12))
                            .foregroundStyle(Color(.tertiaryLabel))
                    }
                    Spacer(minLength: 0)
                }

                HStack(alignment: .bottom, spacing: 10) {
                    TextField(
                        "",
                        text: $commentDraft,
                        prompt: Text("Partagez votre avis…")
                            .foregroundColor(Color(.tertiaryLabel)),
                        axis: .vertical
                    )
                    .font(.system(size: 15))
                    .lineLimit(1...5)
                    .focused($isCommentFieldFocused)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color(.systemGroupedBackground))
                    )

                    Button {
                        Task { await submitComment() }
                    } label: {
                        Image(systemName: "paperplane.fill")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 42, height: 42)
                            .background(
                                Circle().fill(
                                    commentDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isPostingComment
                                    ? Self.accent.opacity(0.4)
                                    : Self.accent
                                )
                            )
                    }
                    .disabled(
                        commentDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || isPostingComment
                    )
                }
            }
        } else {
            Button {
                showAuthForComment = true
            } label: {
                HStack {
                    Image(systemName: "person.crop.circle.badge.plus")
                    Text("Connectez-vous pour commenter")
                        .fontWeight(.semibold)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                }
                .foregroundStyle(Self.accent)
                .padding(14)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Self.accent.opacity(0.1))
                )
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: - Actions

    private func refreshDetail() async {
        if let fresh = try? await BlogService.fetchPost(id: initialPost.id) {
            post = fresh
            displayedViewCount = max(displayedViewCount, fresh.viewCount)
        } else if let fresh = try? await BlogService.fetchPost(slug: initialPost.slug) {
            post = fresh
            displayedViewCount = max(displayedViewCount, fresh.viewCount)
        }
    }

    private func loadComments() async {
        isLoadingComments = true
        defer { isLoadingComments = false }
        do {
            comments = try await BlogService.fetchComments(postId: post.id)
        } catch {
            comments = []
        }
    }

    private func submitComment() async {
        guard !isPostingComment else { return }
        guard auth.isAuthenticated, let userId = auth.currentUser?.id else {
            showAuthForComment = true
            return
        }
        let trimmed = commentDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let profile = auth.profile
        let firstName = profile?.firstName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let resolvedFirst = firstName.isEmpty
            ? (profile?.email.components(separatedBy: "@").first ?? "Voyageur")
            : firstName

        isPostingComment = true
        commentError = nil
        defer { isPostingComment = false }
        do {
            try await BlogService.postComment(
                postId: post.id,
                body: trimmed,
                userId: userId,
                firstName: resolvedFirst,
                avatarUrl: profile?.avatarUrl
            )
            commentDraft = ""
            isCommentFieldFocused = false
            await loadComments()
        } catch {
            commentError = "Impossible de publier le commentaire. Réessayez."
        }
    }

    private func deleteComment(_ comment: BlogComment) async {
        guard !isDeletingComment else { return }
        isDeletingComment = true
        defer {
            isDeletingComment = false
            commentPendingDelete = nil
        }
        do {
            try await BlogService.deleteComment(id: comment.id)
            comments.removeAll { $0.id == comment.id }
        } catch {
            commentError = "Impossible de supprimer le commentaire."
        }
    }
}

// MARK: - Comment row

private struct BlogCommentRow: View {
    let comment: BlogComment
    var canDelete: Bool = false
    var onDelete: (() -> Void)?

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            BlogCommentAvatar(
                image: nil,
                url: comment.avatarURL,
                initials: comment.initials,
                size: 36
            )

            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(comment.displayName)
                        .font(.system(size: 14, weight: .semibold))
                        .lineLimit(1)
                    if let relative = BlogDateFormatting.relative(comment.createdAt) {
                        Text(relative)
                            .font(.system(size: 12))
                            .foregroundStyle(Color(.tertiaryLabel))
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    if canDelete {
                        Button(role: .destructive) {
                            onDelete?()
                        } label: {
                            Image(systemName: "trash")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(.red.opacity(0.85))
                                .frame(width: 28, height: 28)
                                .background(Color.red.opacity(0.1), in: Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Supprimer le commentaire")
                    }
                }

                Text(comment.body)
                    .font(.system(size: 15))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(.systemGroupedBackground))
        )
    }
}

struct BlogCommentAvatar: View {
    let image: UIImage?
    let url: URL?
    let initials: String
    var size: CGFloat = 36

    var body: some View {
        ZStack {
            Circle().fill(Color(.tertiarySystemFill))
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else if let url {
                AsyncImage(url: url) { phase in
                    switch phase {
                    case .success(let img):
                        img.resizable().scaledToFill()
                    case .failure, .empty:
                        initialsLabel
                    @unknown default:
                        initialsLabel
                    }
                }
            } else {
                initialsLabel
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
    }

    private var initialsLabel: some View {
        Text(String(initials.prefix(2)))
            .font(.system(size: size * 0.34, weight: .bold, design: .rounded))
            .foregroundStyle(Color(.secondaryLabel))
    }
}

struct BlogIdentifiedURL: Identifiable, Hashable {
    let id: String
    let url: URL

    init(url: URL) {
        self.url = url
        self.id = url.absoluteString
    }
}
