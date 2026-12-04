import Foundation

public struct Post: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    public let seq: Int
    public let author_id: String
    public let author_name: String
    public let text: String
    public let image_count: Int
    public let created_at: String
    public var likes: Int
    public var liked: Bool
    public var comments: Int
    public var date: Date? { serverDate(created_at) }
}

public struct Comment: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    public let author_id: String
    public let author_name: String
    public let text: String
    public let created_at: String
    public var date: Date? { serverDate(created_at) }
}

/// Lượt thích hoặc bình luận của người khác vào bài của mình.
public struct Activity: Codable, Hashable, Sendable {
    public let post_id: String
    public let user_id: String
    public let user_name: String
    /// `nil` là lượt thích.
    public let comment: String?
    public let post_text: String
    public let created_at: String
    public var unread: Bool
}
