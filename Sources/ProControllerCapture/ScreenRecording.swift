import AppKit
import AVFoundation
import ScreenCaptureKit

struct CaptureDisplay {
    let id: CGDirectDisplayID
    let bounds: CGRect
}

/// Video codec for screen recordings. HEVC is the default; H.264 is there for devices that cannot play HEVC.
enum RecordingCodec: String, CaseIterable {
    case hevc
    case h264

    var title: String {
        switch self {
        case .hevc: "H.265"
        case .h264: "H.264"
        }
    }

    var explanation: String {
        switch self {
        case .hevc: "压缩效率更高。部分 Windows 电脑和聊天软件可能无法直接播放。"
        case .h264: "在多数设备上都能直接播放。"
        }
    }

    var videoCodecType: AVVideoCodecType {
        switch self {
        case .hevc: .hevc
        case .h264: .h264
        }
    }
}

/// One screen recording. Each display is written to its own file.
@MainActor
final class ScreenRecordingSession {
    struct Outcome {
        var files: [URL] = []
        var errors: [String] = []
    }

    private enum FinishEvent {
        case finished
        case failed(any Error)
    }

    private enum RecordingError: LocalizedError {
        case noDisplay
        case timedOut
        case empty

        var errorDescription: String? {
            switch self {
            case .noDisplay: "无法确定要录制的显示器。"
            case .timedOut: "等待录屏文件写入完成超时。"
            case .empty: "没有录到任何画面。"
            }
        }
    }

    @MainActor
    private final class Track {
        let stream: SCStream
        let url: URL
        var output: SCRecordingOutput?
        var relay: RecordingRelay?
        var isRunning = false
        private var finishEvent: FinishEvent?
        private var continuation: CheckedContinuation<Void, Never>?
        private var timeoutTask: Task<Void, Never>?

        init(stream: SCStream, url: URL) {
            self.stream = stream
            self.url = url
        }

        func report(_ event: FinishEvent) {
            guard finishEvent == nil else { return }
            finishEvent = event
            timeoutTask?.cancel()
            continuation?.resume()
            continuation = nil
        }

        func waitUntilFinished() async -> FinishEvent {
            if let finishEvent { return finishEvent }

            timeoutTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(10))
                self?.report(.failed(RecordingError.timedOut))
            }
            await withCheckedContinuation { continuation = $0 }
            return finishEvent ?? .failed(RecordingError.timedOut)
        }
    }

    private final class RecordingRelay: NSObject, SCRecordingOutputDelegate, @unchecked Sendable {
        private let handler: @Sendable (FinishEvent) -> Void

        init(handler: @escaping @Sendable (FinishEvent) -> Void) {
            self.handler = handler
        }

        nonisolated func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) {
            handler(.finished)
        }

        nonisolated func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: any Error) {
            handler(.failed(error))
        }
    }

    private(set) var startedAt: Date?
    private(set) var startError: (any Error)?
    private(set) var startTask: Task<Void, Never>?
    private var tracks: [Track] = []

    func start(displays: [CaptureDisplay], outputURLs: [URL], codec: RecordingCodec) {
        guard startTask == nil else { return }
        startTask = Task { await performStart(displays: displays, outputURLs: outputURLs, codec: codec) }
    }

    /// Stops every stream and waits until the files are written.
    func stop() async -> Outcome {
        await startTask?.value

        for track in tracks where track.isRunning {
            try? await track.stream.stopCapture()
        }

        var outcome = Outcome()
        for track in tracks where track.isRunning {
            let failure: String?
            switch await track.waitUntilFinished() {
            case .finished:
                if startError != nil {
                    failure = nil
                } else if hasContent(at: track.url) {
                    outcome.files.append(track.url)
                    continue
                } else {
                    failure = RecordingError.empty.localizedDescription
                }
            case .failed(let error):
                failure = error.localizedDescription
            }

            if let failure { outcome.errors.append("无法保存录屏「\(track.url.lastPathComponent)」。\(failure)") }
            try? FileManager.default.removeItem(at: track.url)
        }

        tracks = []
        return outcome
    }

    private func performStart(displays: [CaptureDisplay], outputURLs: [URL], codec: RecordingCodec) async {
        var started: [Track] = []
        defer { tracks = started }

        do {
            let available = try await SCShareableContent.current.displays
            for (display, url) in zip(displays, outputURLs) {
                guard let target = available.first(where: { $0.displayID == display.id }) else {
                    throw RecordingError.noDisplay
                }
                let track = try makeTrack(for: target, pixelSize: pixelSize(of: display), at: url, codec: codec)
                started.append(track)
                try await track.stream.startCapture()
                track.isRunning = true
            }
            startedAt = .now
        } catch {
            startError = error
        }
    }

    private func makeTrack(
        for display: SCDisplay, pixelSize: (width: Int, height: Int), at url: URL, codec: RecordingCodec
    ) throws -> Track {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)

        let configuration = SCStreamConfiguration()
        configuration.width = pixelSize.width
        configuration.height = pixelSize.height
        // System audio (not the microphone). Screen Recording permission covers it.
        configuration.capturesAudio = true
        configuration.excludesCurrentProcessAudio = true

        let filter = SCContentFilter(display: display, excludingWindows: [])
        let track = Track(stream: SCStream(filter: filter, configuration: configuration, delegate: nil), url: url)

        let outputConfiguration = SCRecordingOutputConfiguration()
        outputConfiguration.outputURL = url
        // Fall back to H.264 if this Mac cannot encode the chosen codec.
        outputConfiguration.videoCodecType = outputConfiguration.availableVideoCodecTypes.contains(codec.videoCodecType)
            ? codec.videoCodecType : .h264
        let relay = RecordingRelay { [weak track] event in
            Task { @MainActor in track?.report(event) }
        }
        let output = SCRecordingOutput(configuration: outputConfiguration, delegate: relay)
        try track.stream.addRecordingOutput(output)
        track.output = output
        track.relay = relay
        return track
    }

    private func pixelSize(of display: CaptureDisplay) -> (width: Int, height: Int) {
        let mode = CGDisplayCopyDisplayMode(display.id)
        let width = mode?.pixelWidth ?? 0
        let height = mode?.pixelHeight ?? 0
        guard width > 0, height > 0 else {
            return (Int(display.bounds.width) * 2, Int(display.bounds.height) * 2)
        }
        return (width, height)
    }

    private func hasContent(at url: URL) -> Bool {
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber
        return (size?.intValue ?? 0) > 0
    }
}
