import AppKit
import Combine
import GameController
import ImageIO
import Observation
import ScreenCaptureKit
import UniformTypeIdentifiers

@MainActor @Observable
final class CaptureModel {
    var captureEnabled: Bool {
        didSet {
            defaults.set(captureEnabled, forKey: "captureEnabled")
            refreshControllers()
        }
    }

    var captureDestination: CaptureDestination {
        didSet { defaults.set(captureDestination.rawValue, forKey: "captureDestination") }
    }

    var captureScope: CaptureScope {
        didSet { defaults.set(captureScope.rawValue, forKey: "captureScope") }
    }

    private(set) var directory: URL
    private(set) var controllerCount = 0
    private(set) var hasScreenPermission = CGPreflightScreenCaptureAccess()
    private(set) var result: CaptureResult?
    private(set) var clipboardScreenshots: [ClipboardScreenshot] = []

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
        alert.messageText = "无法打开截图目录"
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
                    Task { @MainActor [weak self] in
                        await self?.capture()
                    }
                }
            } else {
                button.pressedChangedHandler = nil
            }
        }
    }

    private func capture() async {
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
            let displays = NSScreen.screens.compactMap { screen in
                let identifier = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
                return identifier.map { CGDisplayBounds($0.uint32Value) }
            }
            let needsWindow = captureScope == .activeDisplay && displays.count > 1
            let frontWindow = needsWindow ? frontWindowBounds() : nil
            let pointer = needsWindow ? CGEvent(source: nil)?.location : nil
            guard let bounds = captureScope.bounds(displays: displays, frontWindow: frontWindow, pointer: pointer) else {
                throw CaptureError.noDisplay
            }
            let png = try await capturePNG(in: bounds)
            let saved = await saveCapture(png, to: target, copyingTo: destination.copiesToClipboard ? .general : nil)
            result = saved
            if saved.copiedToClipboard {
                clipboardScreenshots.insert(ClipboardScreenshot(capturedAt: capturedAt, png: png), at: 0)
                if clipboardScreenshots.count > 30 {
                    clipboardScreenshots.removeLast()
                }
            }
        } catch {
            result = CaptureResult(errors: [error.localizedDescription])
        }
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
    var fileName: String?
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
            result.fileName = target.lastPathComponent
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
