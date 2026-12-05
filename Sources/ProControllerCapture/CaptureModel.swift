import AppKit
import Combine
import GameController
import ImageIO
import Observation
import ScreenCaptureKit
import UniformTypeIdentifiers

@MainActor @Observable
final class CaptureModel {
    /// A second press within this window after the first one turns the press into a double press.
    static let doublePressInterval = Duration.milliseconds(300)

    var captureEnabled: Bool {
        didSet {
            defaults.set(captureEnabled, forKey: "captureEnabled")
            if !captureEnabled, recording != nil {
                Task { await stopRecording() }
            }
            refreshControllers()
        }
    }

    var captureDestination: CaptureDestination {
        didSet { defaults.set(captureDestination.rawValue, forKey: "captureDestination") }
    }

    var captureScope: CaptureScope {
        didSet { defaults.set(captureScope.rawValue, forKey: "captureScope") }
    }

    var recordingCodec: RecordingCodec {
        didSet { defaults.set(recordingCodec.rawValue, forKey: "recordingCodec") }
    }

    private(set) var directory: URL
    private(set) var controllerCount = 0
    private(set) var hasScreenPermission = CGPreflightScreenCaptureAccess()
    private(set) var result: CaptureResult?
    private(set) var isRecording = false
    private(set) var recordingStartedAt: Date?
    private(set) var recordingResult: CaptureResult?
    private(set) var clipboardScreenshots: [ClipboardScreenshot] = []
    @ObservationIgnored private var recording: ScreenRecordingSession?
    @ObservationIgnored private var pendingScreenshot: (id: UUID, task: Task<Void, Never>)?

    @ObservationIgnored private let defaults = UserDefaults.standard
    @ObservationIgnored private var observers = Set<AnyCancellable>()
    @ObservationIgnored private let dateFormat = Date.VerbatimFormatStyle(
        format: "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)).\(minute: .twoDigits).\(second: .twoDigits).\(secondFraction: .fractional(3))",
        timeZone: .current,
        calendar: Calendar(identifier: .gregorian)
    )

    init() {
        defaults.register(defaults: ["captureEnabled": true])
        captureEnabled = defaults.bool(forKey: "captureEnabled")
        captureDestination = defaults.string(forKey: "captureDestination")
            .flatMap(CaptureDestination.init(rawValue:)) ?? .file
        captureScope = defaults.string(forKey: "captureScope").flatMap(CaptureScope.init(rawValue:)) ?? .activeDisplay
        recordingCodec = defaults.string(forKey: "recordingCodec").flatMap(RecordingCodec.init(rawValue:)) ?? .hevc
        let defaultDirectory = URL.picturesDirectory.appending(path: "手柄截图", directoryHint: .isDirectory)
        directory = defaults.string(forKey: "directory").map {
            URL(filePath: $0, directoryHint: .isDirectory)
        } ?? defaultDirectory

        let notifications = NotificationCenter.default
        notifications.publisher(for: .GCControllerDidConnect)
            .merge(with: notifications.publisher(for: .GCControllerDidDisconnect))
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refreshControllers() }
            .store(in: &observers)

        notifications.publisher(for: NSApplication.didBecomeActiveNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refreshPermission() }
            .store(in: &observers)

        GCController.shouldMonitorBackgroundEvents = true
        refreshControllers()
    }

    func selectDirectory() {
        let panel = NSOpenPanel()
        panel.title = "选择截图保存位置"
        panel.prompt = "选择"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = directory
        panel.level = .modalPanel
        panel.begin { [weak self] response in
            guard response == .OK, let self, let selected = panel.url else { return }
            self.directory = selected
            self.defaults.set(selected.path, forKey: "directory")
        }
        panel.orderFrontRegardless()
        NSApp.activate()
    }

    func openDirectory() {
        let message: String
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            if NSWorkspace.shared.open(directory) { return }
            message = directory.path
        } catch {
            message = error.localizedDescription
        }

        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = "无法打开保存目录"
        alert.informativeText = message
        alert.runModal()
    }

    func requestPermission() {
        if !CGPreflightScreenCaptureAccess(), !CGRequestScreenCaptureAccess() {
            let settings = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!
            NSWorkspace.shared.open(settings)
        }
        refreshPermission()
    }

    private func refreshPermission() {
        hasScreenPermission = CGPreflightScreenCaptureAccess()
    }

    private func refreshControllers() {
        let buttons = GCController.controllers().compactMap { controller in
            guard controller.productCategory == "Switch Pro Controller" else { return nil as GCControllerButtonInput? }
            return controller.physicalInputProfile.buttons[GCInputButtonShare]
        }
        controllerCount = buttons.count

        for button in buttons {
            button.preferredSystemGestureState = captureEnabled ? .disabled : .enabled
            if captureEnabled {
                button.pressedChangedHandler = { [weak self] _, _, pressed in
                    guard pressed else { return }
                    Task { @MainActor [weak self] in self?.handleCaptureButton() }
                }
            } else {
                button.pressedChangedHandler = nil
            }
        }
    }

    /// A single press takes a screenshot, a double press starts a recording,
    /// and a press during a recording ends it and saves the file.
    private func handleCaptureButton() {
        guard captureEnabled else { return }

        if recording != nil {
            Task { await stopRecording() }
        } else if let pending = pendingScreenshot {
            pending.task.cancel()
            pendingScreenshot = nil
            startRecording()
        } else {
            let id = UUID()
            pendingScreenshot = (id, Task { [weak self] in
                await self?.capture(deadline: .now + Self.doublePressInterval)
                if self?.pendingScreenshot?.id == id { self?.pendingScreenshot = nil }
            })
        }
    }

    private var displays: [CaptureDisplay] {
        NSScreen.screens.compactMap { screen in
            let identifier = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
            return identifier.map { CaptureDisplay(id: CGDirectDisplayID($0.uint32Value), bounds: CGDisplayBounds($0.uint32Value)) }
        }
    }

    /// The area to capture right now, following the capture scope.
    private func captureBounds(of displays: [CGRect]) -> CGRect? {
        let needsWindow = captureScope == .activeDisplay && displays.count > 1
        let frontWindow = needsWindow ? frontWindowBounds() : nil
        let pointer = needsWindow ? CGEvent(source: nil)?.location : nil
        return captureScope.bounds(displays: displays, frontWindow: frontWindow, pointer: pointer)
    }

    private func capture(deadline: ContinuousClock.Instant) async {
        guard captureEnabled else { return }
        refreshPermission()
        guard hasScreenPermission else {
            result = CaptureResult(errors: ["请先在系统设置中允许本应用录制屏幕。"])
            return
        }

        let capturedAt = Date.now
        let destination = captureDestination
        let target = destination.savesToFile ? directory.appending(path: "截图 \(dateFormat.format(capturedAt)).png") : nil
        do {
            let displays = displays.map(\.bounds)
            guard let bounds = captureBounds(of: displays) else { throw CaptureError.noDisplay }
            let png = try await capturePNG(in: bounds)
            // The picture is taken at once. Only saving waits, so that a quick second press
            // can still turn this press into a double press instead of a screenshot.
            try await Task.sleep(until: deadline, clock: .continuous)
            let saved = await saveCapture(png, to: target, copyingTo: destination.copiesToClipboard ? .general : nil)
            result = saved
            if saved.copiedToClipboard {
                clipboardScreenshots.insert(ClipboardScreenshot(capturedAt: capturedAt, png: png), at: 0)
                if clipboardScreenshots.count > 30 {
                    clipboardScreenshots.removeLast()
                }
            }
        } catch is CancellationError {
            // The press became a double press.
        } catch {
            result = CaptureResult(errors: [error.localizedDescription])
        }
    }

    private func startRecording() {
        guard recording == nil else { return }
        refreshPermission()
        guard hasScreenPermission else {
            recordingResult = CaptureResult(errors: ["请先在系统设置中允许本应用录制屏幕。"])
            return
        }

        let all = displays
        let bounds = captureBounds(of: all.map(\.bounds))
        let selected = captureScope == .allDisplays ? all : all.filter { $0.bounds == bounds }
        guard !selected.isEmpty else {
            recordingResult = CaptureResult(errors: [CaptureError.noDisplay.localizedDescription])
            return
        }

        let name = "录屏 \(dateFormat.format(.now))"
        let urls = selected.count == 1
            ? [directory.appending(path: "\(name).mp4")]
            : selected.indices.map { directory.appending(path: "\(name) 显示器 \($0 + 1).mp4") }

        let session = ScreenRecordingSession()
        recording = session
        isRecording = true
        session.start(displays: selected, outputURLs: urls, codec: recordingCodec)

        Task { [weak self] in
            await session.startTask?.value
            guard let self, recording === session else { return }
            if session.startError == nil {
                recordingStartedAt = session.startedAt
            } else {
                await stopRecording()
            }
        }
    }

    func stopRecording() async {
        guard let session = recording else { return }
        recording = nil
        isRecording = false
        let startedAt = recordingStartedAt
        recordingStartedAt = nil

        let outcome = await session.stop()
        guard session.startError == nil else {
            recordingResult = CaptureResult(errors: ["无法开始录屏。\(session.startError?.localizedDescription ?? "")"])
            return
        }
        recordingResult = CaptureResult(
            fileNames: outcome.files.map(\.lastPathComponent),
            duration: startedAt.map { Duration.seconds(Date.now.timeIntervalSince($0)) },
            errors: outcome.errors
        )
    }

    private func frontWindowBounds() -> CGRect? {
        guard let foreground = NSWorkspace.shared.frontmostApplication,
              let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return nil }

        let normalLayer = CGWindowLevelForKey(.normalWindow)
        for window in windows {
            guard window[kCGWindowOwnerPID as String] as? pid_t == foreground.processIdentifier,
                  window[kCGWindowLayer as String] as? Int32 == normalLayer,
                  let bounds = window[kCGWindowBounds as String] as? [String: Any],
                  let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary), !rect.isEmpty else { continue }
            return rect
        }
        return nil
    }
}

enum CaptureDestination: String, CaseIterable {
    case file
    case clipboard
    case fileAndClipboard

    var savesToFile: Bool { self != .clipboard }
    var copiesToClipboard: Bool { self != .file }

    var title: String {
        switch self {
        case .file: "仅文件"
        case .clipboard: "仅剪贴板"
        case .fileAndClipboard: "文件和剪贴板"
        }
    }
}

struct CaptureResult {
    var fileNames: [String] = []
    var duration: Duration?
    var copiedToClipboard = false
    var errors: [String] = []
}

private enum CaptureError: LocalizedError {
    case noDisplay
    case imageEncoding

    var errorDescription: String? {
        switch self {
        case .noDisplay: "无法确定要截取的显示器。"
        case .imageEncoding: "无法将截图转换为 PNG。"
        }
    }
}

@concurrent private func capturePNG(in bounds: CGRect) async throws -> Data {
    let image = try await SCScreenshotManager.captureImage(in: bounds)
    let png = NSMutableData()
    guard let encoder = CGImageDestinationCreateWithData(png, UTType.png.identifier as CFString, 1, nil) else {
        throw CaptureError.imageEncoding
    }
    CGImageDestinationAddImage(encoder, image, nil)
    guard CGImageDestinationFinalize(encoder) else { throw CaptureError.imageEncoding }

    return png as Data
}

@MainActor
func saveCapture(_ png: Data, to target: URL?, copyingTo pasteboard: NSPasteboard?) async -> CaptureResult {
    var result = CaptureResult()
    if let target {
        do {
            try await writeCapture(png, to: target)
            result.fileNames = [target.lastPathComponent]
        } catch {
            result.errors.append("无法保存截图文件。\(error.localizedDescription)")
        }
    }
    if let pasteboard {
        result.copiedToClipboard = copyCapturePNG(png, to: pasteboard)
        if !result.copiedToClipboard {
            result.errors.append("无法将截图复制到剪贴板。")
        }
    }
    return result
}

@MainActor
func copyCapturePNG(_ png: Data, to pasteboard: NSPasteboard) -> Bool {
    pasteboard.clearContents()
    return pasteboard.setData(png, forType: .png)
}

@concurrent private func writeCapture(_ png: Data, to target: URL) async throws {
    try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
    try png.write(to: target, options: .atomic)
}
