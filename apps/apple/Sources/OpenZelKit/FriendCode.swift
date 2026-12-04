import CoreImage
import Foundation

/// Mã kết bạn chỉ chứa id người dùng, không chứa số điện thoại.
public enum FriendCode {
    private static let prefix = "openzel:user:"

    public static func text(for userId: String) -> String { prefix + userId }

    private static let groupPrefix = "openzel:group:"

    public static func groupText(for code: String) -> String { groupPrefix + code }

    public static func groupCode(from text: String) -> String? { id(in: text, after: groupPrefix) }

    public static func userId(from text: String) -> String? { id(in: text, after: prefix) }

    private static func id(in text: String, after prefix: String) -> String? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasPrefix(prefix), let id = UUID(uuidString: String(text.dropFirst(prefix.count)))
        else { return nil }
        return id.uuidString.lowercased()
    }

    public static func qrImage(of text: String) -> CGImage? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(text.utf8), forKey: "inputMessage")
        // Phóng to để quét được, thêm viền trắng quanh mã.
        guard let code = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)) else { return nil }
        let frame = code.extent.insetBy(dx: -32, dy: -32)
        let image = code.composited(over: CIImage(color: .white).cropped(to: frame))
        return CIContext().createCGImage(image, from: frame)
    }

    /// Đọc chữ trong các mã QR có trên ảnh.
    public static func texts(inImage data: Data) -> [String] {
        guard let image = CIImage(data: data),
              let detector = CIDetector(ofType: CIDetectorTypeQRCode, context: nil, options: nil)
        else { return [] }
        return detector.features(in: image).compactMap { ($0 as? CIQRCodeFeature)?.messageString }
    }
}
