import AVFoundation
import Observation
import OpenZelKit

/// Ghi tin nhắn thoại ra file tạm, xoá ngay sau khi đọc vào bộ nhớ.
@MainActor @Observable
final class VoiceRecorder {
    private(set) var started: Date?
    private var recorder: AVAudioRecorder?

    func start() async throws {
        // Không đóng gói .app thì xin quyền micro sẽ làm app bị tắt.
        guard Bundle.main.bundleIdentifier != nil, await AVCaptureDevice.requestAccess(for: .audio)
        else { throw APIError("no_microphone") }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).m4a")
        let recorder = try AVAudioRecorder(url: url, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 22_050,
            AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 32_000,
        ])
        // Tối đa 5 phút.
        guard recorder.record(forDuration: 300) else { throw APIError("no_microphone") }
        self.recorder = recorder
        started = Date()
    }

    /// Trả về nội dung và tên file; `nil` nếu ngắn dưới 1 giây hoặc huỷ.
    func stop(keep: Bool) -> (data: Data, name: String)? {
        guard let recorder, let started else { return nil }
        let seconds = min(300, Int(Date().timeIntervalSince(started).rounded()))
        recorder.stop()
        self.recorder = nil
        self.started = nil
        defer { try? FileManager.default.removeItem(at: recorder.url) }
        guard keep, seconds >= 1, let data = try? Data(contentsOf: recorder.url) else { return nil }
        return (data, FileRef.voiceName(seconds: seconds))
    }
}

/// Phát từ bộ nhớ, không ghi bản rõ ra đĩa.
@MainActor @Observable
final class VoicePlayer: NSObject, AVAudioPlayerDelegate {
    private(set) var playing = false
    private var player: AVAudioPlayer?

    func toggle(_ data: Data) throws {
        if playing { return stop() }
        let player = try AVAudioPlayer(data: data)
        player.delegate = self
        self.player = player
        playing = player.play()
    }

    func stop() {
        player?.stop()
        player = nil
        playing = false
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in self.playing = false }
    }
}
