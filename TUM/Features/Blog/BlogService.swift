import Foundation

enum BlogService {
    private static let listSelect = """
    id,slug,title,excerpt,cover_image_url,published_at,created_at,updated_at,\
    network_id,network_name,view_count,\
    category:blog_categories(id,name,slug),\
    author:users!blog_posts_author_id_fkey(first_name,last_name,avatar_url),\
    comment_count:blog_comments(count)
    """

    private static let detailSelect = """
    id,slug,title,excerpt,content,cover_image_url,published_at,created_at,updated_at,\
    network_id,network_name,view_count,\
    category:blog_categories(id,name,slug),\
    author:users!blog_posts_author_id_fkey(first_name,last_name,avatar_url),\
    comment_count:blog_comments(count)
    """

    private static let commentSelect =
        "id,post_id,user_id,body,author_first_name,author_avatar_url,created_at"

    // MARK: - Public reads

    static func fetchCategories() async throws -> [BlogCategory] {
        try await SupabaseService.shared.fetch(
            from: "blog_categories",
            query: ["is_active": "eq.true"],
            select: "id,name,slug,description,sort_order",
            order: "sort_order.asc"
        )
    }

    static func fetchPosts(categoryId: String? = nil, limit: Int = 40) async throws -> [BlogPost] {
        var query: [String: String] = ["status": "eq.published"]
        if let categoryId, !categoryId.isEmpty {
            query["category_id"] = "eq.\(categoryId)"
        }
        return try await SupabaseService.shared.fetch(
            from: "blog_posts",
            query: query,
            select: listSelect,
            order: "published_at.desc.nullslast",
            limit: limit
        )
    }

    static func fetchPost(id: String) async throws -> BlogPost? {
        let rows: [BlogPost] = try await SupabaseService.shared.fetch(
            from: "blog_posts",
            query: [
                "id": "eq.\(id)",
                "status": "eq.published"
            ],
            select: detailSelect,
            limit: 1
        )
        return rows.first
    }

    static func fetchPost(slug: String) async throws -> BlogPost? {
        let rows: [BlogPost] = try await SupabaseService.shared.fetch(
            from: "blog_posts",
            query: [
                "slug": "eq.\(slug)",
                "status": "eq.published"
            ],
            select: detailSelect,
            limit: 1
        )
        return rows.first
    }

    // MARK: - Comments

    static func fetchComments(postId: String) async throws -> [BlogComment] {
        try await SupabaseService.shared.fetch(
            from: "blog_comments",
            query: ["post_id": "eq.\(postId)"],
            select: commentSelect,
            order: "created_at.asc"
        )
    }

    static func postComment(
        postId: String,
        body: String,
        userId: String,
        firstName: String,
        avatarUrl: String?
    ) async throws {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw SupabaseError.decodingError("Commentaire vide")
        }
        let capped = String(trimmed.prefix(1000))
        let first = firstName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !first.isEmpty else {
            throw SupabaseError.decodingError("Prénom manquant pour publier un commentaire")
        }

        try await SupabaseService.shared.insert(
            into: "blog_comments",
            values: BlogCommentInsertPayload(
                postId: postId,
                userId: userId,
                body: capped,
                authorFirstName: first,
                authorAvatarUrl: avatarUrl
            )
        )
    }

    static func deleteComment(id: String) async throws {
        try await SupabaseService.shared.delete(
            from: "blog_comments",
            query: ["id": "eq.\(id)"]
        )
    }

    // MARK: - Views

    /// Incrémente une vue à chaque ouverture. Retourne le nouveau total.
    @discardableResult
    static func recordView(postId: String) async -> Int? {
        do {
            let next: Int = try await SupabaseService.shared.rpcOne(
                "increment_blog_view_count",
                params: ["post_id": postId]
            )
            return max(0, next)
        } catch {
            return nil
        }
    }
}

private struct BlogCommentInsertPayload: Encodable {
    let postId: String
    let userId: String
    let body: String
    let authorFirstName: String
    let authorAvatarUrl: String?

    enum CodingKeys: String, CodingKey {
        case postId = "post_id"
        case userId = "user_id"
        case body
        case authorFirstName = "author_first_name"
        case authorAvatarUrl = "author_avatar_url"
    }
}
