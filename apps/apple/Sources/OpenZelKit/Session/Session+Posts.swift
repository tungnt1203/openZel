import Foundation

/// Nhật ký và khoảnh khắc. KHÔNG mã hoá đầu cuối: server đọc được.
/// Không lưu trên máy, mỗi lần mở thì tải lại.
extension Session {
    public func posts(moment: Bool = false, author: String? = nil, before: Int? = nil) async throws -> [Post] {
        try await api.get(
            "/v1/posts?moment=\(moment)" + (author.map { "&author=\($0)" } ?? "")
                + (before.map { "&before=\($0)" } ?? ""))
    }

    public func post(_ postId: String) async throws -> Post {
        try await api.get("/v1/posts/\(postId)")
    }

    public func activity() async throws -> [Activity] {
        try await api.get("/v1/posts/activity")
    }

    public func markActivitySeen(until: String) async throws {
        _ = try await api.request("PUT", "/v1/posts/activity", body: ["until": until])
    }

    /// Ảnh được thu nhỏ và bỏ thông tin kèm theo trước khi gửi.
    public func createPost(_ text: String, images: [Data], moment: Bool = false) async throws {
        struct New: Encodable { let text: String; let images: [Data]; let moment: Bool }
        let photos = try images.map(Files.photo)
        _ = try await api.request("POST", "/v1/posts", body: New(text: text, images: photos, moment: moment))
    }

    public func postImage(_ postId: String, _ index: Int) async throws -> Data {
        try await api.raw("GET", "/v1/posts/\(postId)/images/\(index)")
    }

    public func deletePost(_ postId: String) async throws {
        _ = try await api.request("DELETE", "/v1/posts/\(postId)")
    }

    public func like(_ on: Bool, postId: String) async throws {
        _ = try await api.request(on ? "PUT" : "DELETE", "/v1/posts/\(postId)/like")
    }

    public func comments(_ postId: String) async throws -> [Comment] {
        try await api.get("/v1/posts/\(postId)/comments")
    }

    public func comment(_ text: String, postId: String) async throws {
        _ = try await api.request("POST", "/v1/posts/\(postId)/comments", body: ["text": text])
    }

    public func deleteComment(_ commentId: String, postId: String) async throws {
        _ = try await api.request("DELETE", "/v1/posts/\(postId)/comments/\(commentId)")
    }
}
