import CoreImage
import Foundation

/// Mã kết bạn chỉ chứa id người dùng, không chứa số điện thoại.
public enum FriendCode {
    private static let prefix = "openzel:user:"

    public static func text(for userId: String) -> String { prefix + userId }

    public static func userId(from text: String) -> String? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasPrefix(prefix), let id = UUID(uuidString: String(text.dropFirst(prefix.count)))
        else { return nil }
        return id.uuidString.lowercased()
    }

    public static func qrImage(for userId: String) -> CGImage? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(text(for: userId).utf8), forKey: "inputMessage")
        // Phóng to để quét được, thêm viền trắng quanh mã.
        guard let code = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)) else { return nil }
        let frame = code.extent.insetBy(dx: -32, dy: -32)
        let image = code.composited(over: CIImage(color: .white).cropped(to: frame))
        return CIContext().createCGImage(image, from: frame)
    }

    /// Đọc mã từ một ảnh chứa QR.
    public static func userId(inImage data: Data) -> String? {
        guard let image = CIImage(data: data),
              let detector = CIDetector(ofType: CIDetectorTypeQRCode, context: nil, options: nil)
        else { return nil }
        return detector.features(in: image)
            .compactMap { ($0 as? CIQRCodeFeature)?.messageString.flatMap(userId(from:)) }
            .first
    }
}
