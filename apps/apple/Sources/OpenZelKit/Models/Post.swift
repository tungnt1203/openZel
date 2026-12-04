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
