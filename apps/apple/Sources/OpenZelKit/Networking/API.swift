import Foundation

/// Kiểu dữ liệu phải khớp `openzel-protocol` và docs/03.
public struct User: Codable, Hashable, Identifiable {
    public let id: String
    public let display_name: String
    public init(id: String, display_name: String) {
        self.id = id
        self.display_name = display_name
    }
}

public struct FriendList: Codable {
    public var friends: [User] = []
    public var incoming: [User] = []
    public var outgoing: [User] = []
    public init() {}
}

public struct GroupMember: Codable, Hashable, Identifiable {
    public let id: String
    public let display_name: String
    /// Trưởng nhóm.
    public let admin: Bool
    /// Dữ liệu cũ trên máy không có.
    public let deputy: Bool?
    public var manages: Bool { admin || deputy == true }
}

public struct JoinRequest: Codable, Hashable, Identifiable {
    public let id: String
    public let display_name: String
}

public struct Joined: Codable {
    public let group_id: String
    public let name: String
    public let pending: Bool
}

public struct Profile: Codable, Hashable, Sendable {
    public let id: String
    public let display_name: String
    public let bio: String
    /// Đổi mỗi lần đổi ảnh; `nil` là chưa có.
    public let avatar: String?
    public let cover: String?
    /// Chỉ có với bạn bè đang cho xem trạng thái.
    public let online: Bool
    public let last_seen: String?
    /// Cài đặt của chính mình.
    public let show_online: Bool?
    public let gender: String?
    public let birthday: String?
}

struct RemoteGroup: Codable {
    let id: String
    let name: String
    let last_seq: Int
    let members: [GroupMember]
    let device_keys: [Data]
    let admins_only: Bool
    let approval: Bool
    let link_code: String?
    let requests: [JoinRequest]
    let avatar: String?
}

struct LoginResponse: Codable { let token: String; let user: User }
struct RemoteConversation: Codable {
    let id: String
    let peer: User
    let last_seq: Int
    let pending: Bool
    let device_keys: [Data]
}
struct GroupInfoResponse: Codable { let group_info: Data; let epoch: UInt64 }
struct KeyPackagesResponse: Codable { let packages: [Data] }
struct DeviceResponse: Codable { let device_id: String }

public struct DeviceInfo: Codable, Identifiable, Hashable {
    public let id: String
    public let name: String
    public let current: Bool
}

func serverDate(_ text: String) -> Date? {
    try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true))
}

extension Profile {
    public var lastSeenDate: Date? { last_seen.flatMap(serverDate) }
}

struct RemoteMessage: Codable {
    let seq: Int
    let sender_id: String
    let sender_device_id: String?
    let epoch: UInt64
    let client_msg_id: String
    let kind: String
    let ciphertext: Data
    let created_at: String

    var date: Date? { serverDate(created_at) }
}

/// Mã lỗi do server trả, hoặc `offline`.
public struct APIError: Error, Equatable {
    public let code: String
    public init(_ code: String) { self.code = code }
}

struct API {
    let base: URL
    var token: String?

    /// `Data` được mã hoá thành base64 theo mặc định của JSONEncoder.
    func request(_ method: String, _ path: String, body: (any Encodable)? = nil) async throws -> (Int, Data) {
        var request = URLRequest(url: URL(string: base.absoluteString + path)!)
        request.httpMethod = method
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(body)
        }
        let result: (Data, URLResponse)
        do { result = try await URLSession.shared.data(for: request) } catch { throw APIError("offline") }
        let status = (result.1 as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let code = (try? JSONDecoder().decode([String: String].self, from: result.0))?["code"]
            throw APIError(code ?? "http_\(status)")
        }
        return (status, result.0)
    }

    /// Gửi hoặc nhận dữ liệu nhị phân.
    func raw(_ method: String, _ path: String, body: Data? = nil) async throws -> Data {
        var request = URLRequest(url: URL(string: base.absoluteString + path)!)
        request.httpMethod = method
        request.timeoutInterval = 120
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if body != nil { request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type") }
        let result: (Data, URLResponse)
        do {
            if let body {
                result = try await URLSession.shared.upload(for: request, from: body)
            } else {
                result = try await URLSession.shared.data(for: request)
            }
        } catch { throw APIError("offline") }
        let status = (result.1 as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let code = (try? JSONDecoder().decode([String: String].self, from: result.0))?["code"]
            throw APIError(code ?? "http_\(status)")
        }
        return result.0
    }

    func get<T: Decodable>(_ path: String) async throws -> T {
        try JSONDecoder().decode(T.self, from: try await request("GET", path).1)
    }

    func post<T: Decodable>(_ path: String, body: (any Encodable)? = nil) async throws -> T {
        try JSONDecoder().decode(T.self, from: try await request("POST", path, body: body).1)
    }

    func webSocket() -> URLSessionWebSocketTask {
        var parts = URLComponents(url: base, resolvingAgainstBaseURL: false)!
        parts.scheme = parts.scheme == "https" ? "wss" : "ws"
        parts.path = "/v1/ws"
        var request = URLRequest(url: parts.url!)
        request.setValue("Bearer \(token ?? "")", forHTTPHeaderField: "Authorization")
        return URLSession.shared.webSocketTask(with: request)
    }
}
