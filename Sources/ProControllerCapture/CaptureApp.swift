import SwiftUI
import Observation

private enum CaptureTab: Hashable {
    case settings
    case about
}

private enum CaptureMenuWindow {
    case main(CaptureTab)
    case clipboard
}

private struct ControllerStatus {
    let connected: Bool

    var title: String { connected ? "已连接" : "未连接" }
    var color: NSColor { connected ? .systemGreen : .systemRed }

    var menuIcon: NSImage {
        let color = color
        return NSImage(size: NSSize(width: 8, height: 8), flipped: false) { rect in
            color.setFill()
            NSBezierPath(ovalIn: rect).fill()
            return true
        }
    }
}

@main
struct CaptureApp: App {
    @NSApplicationDelegateAdaptor(CaptureAppDelegate.self) private var appDelegate
    @State private var model = CaptureModel()
    @State private var selectedTab: CaptureTab = .settings

    var body: some Scene {
        Window("手柄截图", id: "settings") {
            CaptureWindow(model: model, selectedTab: $selectedTab, appDelegate: appDelegate)
        }
        .defaultLaunchBehavior(.presented)
        .windowResizability(.contentSize)

        Window("剪贴板截图", id: "clipboard") {
            ClipboardHistoryView(model: model)
                .onAppear { NSApp.setActivationPolicy(.regular) }
        }
        .defaultSize(width: 760, height: 510)
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)
        .commandsRemoved()
    }
}

private struct CaptureWindow: View {
    @Environment(\.openWindow) private var openWindow
    let model: CaptureModel
    @Binding var selectedTab: CaptureTab
    let appDelegate: CaptureAppDelegate

    var body: some View {
        TabView(selection: $selectedTab) {
            Tab("设置", systemImage: "gearshape", value: .settings) {
                CaptureSettingsView(model: model)
            }
            Tab("关于", systemImage: "info.circle", value: .about) {
                CaptureAboutView(updates: appDelegate.updates)
            }
        }
        .frame(width: 560)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear {
            NSApp.setActivationPolicy(.regular)
            appDelegate.installMenu(model: model) { [selection = $selectedTab, openWindow] target in
                let windowID: String
                switch target {
                case .main(let tab):
                    selection.wrappedValue = tab
                    windowID = "settings"
                case .clipboard:
                    windowID = "clipboard"
                }
                openWindow(id: windowID)
                Task { @MainActor in
                    NSApp.activate()
                    if let window = NSApp.windows.first(where: { $0.identifier?.rawValue == windowID }) {
                        window.level = .floating
                        window.makeKeyAndOrderFront(nil)
                        window.orderFrontRegardless()
                    }
                }
            }
        }
    }
}

@MainActor
private final class CaptureAppDelegate: NSObject, NSApplicationDelegate {
    let updates = UpdateModel()
    private var statusItem: NSStatusItem?
    private var model: CaptureModel?

    func applicationDidFinishLaunching(_ notification: Notification) {
        updates.scheduleAutomaticChecks()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        sender.setActivationPolicy(.accessory)
        return false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model, model.isRecording else { return .terminateNow }
        // Let the recording file finish writing first.
        Task { @MainActor in
            await model.stopRecording()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func installMenu(model: CaptureModel, show: @escaping (CaptureMenuWindow) -> Void) {
        guard statusItem == nil else { return }
        self.model = model

        let menu = NSHostingMenu(rootView: CaptureMenu(model: model, show: show).labelStyle(.titleAndIcon))
        menu.showsStateColumn = false
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.menu = menu
        statusItem = item
        updateStatusIcon(model: model)
    }

    private func updateStatusIcon(model: CaptureModel) {
        withObservationTracking {
            let captureEnabled = model.captureEnabled
            let recording = model.isRecording
            let description: String = recording ? "正在录屏" : captureEnabled ? "手柄截图已启用" : "手柄截图已停用"
            let button = statusItem?.button
            button?.image = CaptureStatusIcon.image(captureEnabled: captureEnabled, recording: recording)
            button?.toolTip = description
            button?.setAccessibilityLabel(description)
        } onChange: { [weak self] in
            Task { @MainActor in self?.updateStatusIcon(model: model) }
        }
    }
}

private struct CaptureMenu: View {
    @Bindable var model: CaptureModel
    let show: (CaptureMenuWindow) -> Void

    var body: some View {
        let status = ControllerStatus(connected: model.controllerCount > 0)

        Label {
            Text("手柄\(status.title)")
        } icon: {
            Image(nsImage: status.menuIcon)
                .renderingMode(.original)
        }
        Divider()

        Button {
            model.captureEnabled.toggle()
        } label: {
            Label(model.captureEnabled ? "停用手柄截图" : "启用手柄截图",
                  systemImage: model.captureEnabled ? "pause.circle" : "camera.viewfinder")
        }
        Menu {
            Button(action: model.openDirectory) { Label("保存目录", systemImage: "folder") }
            Button { show(.clipboard) } label: { Label("剪贴板", systemImage: "clipboard") }
        } label: {
            Label("打开", systemImage: "folder.fill")
        }
        Menu {
            CaptureScopePicker(selection: $model.captureScope)
                .pickerStyle(.inline)
                .labelsHidden()
        } label: {
            Label("截图范围", systemImage: "display")
        }
        Menu {
            CaptureDestinationPicker(selection: $model.captureDestination)
                .pickerStyle(.inline)
                .labelsHidden()
        } label: {
            Label("保存方式", systemImage: "square.and.arrow.down")
        }
        Menu {
            RecordingCodecPicker(selection: $model.recordingCodec)
                .pickerStyle(.inline)
                .labelsHidden()
        } label: {
            Label("录屏编码", systemImage: "video")
        }
        Button(action: model.selectDirectory) { Label("选择保存目录…", systemImage: "folder") }

        if model.isRecording {
            Divider()
            Label {
                Text("正在录屏")
            } icon: {
                Image(systemName: "record.circle")
                    .foregroundStyle(.red)
            }
            Button {
                Task { await model.stopRecording() }
            } label: {
                Label("结束录屏并保存", systemImage: "stop.circle")
            }
        }

        if !model.hasScreenPermission {
            Divider()
            Button(action: model.requestPermission) { Label("设置截屏权限…", systemImage: "lock.shield") }
        }

        Divider()
        Button { show(.main(.settings)) } label: { Label("设置", systemImage: "gearshape") }
        Button { show(.main(.about)) } label: { Label("关于", systemImage: "info.circle") }
        Button { NSApp.terminate(nil) } label: { Label("退出", systemImage: "power") }
            .keyboardShortcut("q")
    }
}

private struct CaptureScopePicker: View {
    @Binding var selection: CaptureScope

    var body: some View {
        Picker("截图范围", selection: $selection) {
            ForEach(CaptureScope.allCases, id: \.self) { scope in
                Text(scope.title).tag(scope)
            }
        }
    }
}

private struct CaptureDestinationPicker: View {
    @Binding var selection: CaptureDestination

    var body: some View {
        Picker("保存方式", selection: $selection) {
            ForEach(CaptureDestination.allCases, id: \.self) { destination in
                Text(destination.title).tag(destination)
            }
        }
    }
}

private struct RecordingCodecPicker: View {
    @Binding var selection: RecordingCodec

    var body: some View {
        Picker("录屏编码", selection: $selection) {
            ForEach(RecordingCodec.allCases, id: \.self) { codec in
                Text(codec.title).tag(codec)
            }
        }
    }
}

private struct CaptureSettingsView: View {
    @Bindable var model: CaptureModel

    var body: some View {
        let status = ControllerStatus(connected: model.controllerCount > 0)

        Form {
            Section("截屏") {
                Toggle(isOn: $model.captureEnabled) {
                    LabeledContent {
                        EmptyView()
                    } label: {
                        Text("启用手柄截图")
                        Text("开启后，按下 Switch Pro 手柄的截图键即可截屏。")
                    }
                }
                LabeledContent("Switch Pro 手柄") {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(Color(nsColor: status.color))
                            .frame(width: 7, height: 7)
                            .accessibilityHidden(true)
                        Text(status.title)
                            .foregroundStyle(.secondary)
                    }
                }
                LabeledContent {
                    CaptureScopePicker(selection: $model.captureScope)
                        .pickerStyle(.menu)
                        .labelsHidden()
                } label: {
                    Text("截图范围")
                    Text(model.captureScope.explanation)
                }
            }

            Section("保存位置") {
                CaptureDestinationPicker(selection: $model.captureDestination)
                    .pickerStyle(.menu)
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("保存目录")
                        Text(model.directory.path)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .truncationMode(.middle)
                            .help(model.directory.path)
                    }
                    Spacer(minLength: 0)
                    Button("选择目录…", action: model.selectDirectory)
                    Button("打开目录", action: model.openDirectory)
                }
            }

            Section("录屏") {
                LabeledContent {
                    RecordingStatusText(model: model)
                } label: {
                    Text("手柄录屏")
                    Text("快速连按两次截图键开始录屏，录屏时单按截图键结束。视频连同系统声音以 MP4 保存到保存目录，不录制麦克风。")
                }
                LabeledContent {
                    RecordingCodecPicker(selection: $model.recordingCodec)
                        .pickerStyle(.menu)
                        .labelsHidden()
                } label: {
                    Text("视频编码")
                    Text(model.recordingCodec.explanation)
                }
            }

            if !model.hasScreenPermission {
                Section("权限") {
                    LabeledContent {
                        Button("前往授权…", action: model.requestPermission)
                    } label: {
                        Text("需要屏幕录制权限")
                        Text("授权后，按 macOS 的提示重新打开应用。")
                    }
                }
            }

            if let result = model.result {
                Section("上次截图") {
                    CaptureResultRows(result: result)
                }
            }

            if let result = model.recordingResult {
                Section("上次录屏") {
                    CaptureResultRows(result: result)
                }
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct RecordingStatusText: View {
    let model: CaptureModel

    var body: some View {
        if !model.isRecording {
            Text("未在录屏")
                .foregroundStyle(.secondary)
        } else if let startedAt = model.recordingStartedAt {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let elapsed = Duration.seconds(context.date.timeIntervalSince(startedAt))
                Text("正在录屏 " + elapsed.formatted(.time(pattern: .minuteSecond)))
                    .foregroundStyle(.red)
            }
        } else {
            Text("正在开始…")
                .foregroundStyle(.red)
        }
    }
}

private struct CaptureResultRows: View {
    let result: CaptureResult

    var body: some View {
        ForEach(result.fileNames, id: \.self) { name in
            LabeledContent("已保存", value: name)
        }
        if let duration = result.duration {
            LabeledContent("时长", value: duration.formatted(.time(pattern: .minuteSecond)))
        }
        if result.copiedToClipboard {
            Text("已复制到剪贴板。")
        }
        ForEach(result.errors, id: \.self) { message in
            Label(message, systemImage: "exclamationmark.circle")
                .foregroundStyle(.red)
        }
    }
}

private struct SoftwareUpdateSettings: View {
    @Bindable var updates: UpdateModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 16) {
                Toggle("自动检查更新", isOn: $updates.automaticallyChecks)
                    .toggleStyle(.checkbox)
                Spacer()
                Button("检查更新") { Task { await updates.check() } }
                    .disabled(updates.status.isChecking)
            }

            Group {
                switch updates.status {
                case .idle:
                    EmptyView()
                case .checking:
                    ProgressView("正在检查更新…")
                        .controlSize(.small)
                case .noRelease:
                    Text("当前仓库尚无正式发布版本。")
                        .foregroundStyle(.secondary)
                case .upToDate:
                    Text("当前已是最新版本。")
                        .foregroundStyle(.secondary)
                case .available(let version, let url):
                    Link("发现新版本 \(version)，查看发布详情", destination: url)
                case .failed(let message):
                    Label(message, systemImage: "exclamationmark.circle")
                        .foregroundStyle(.red)
                }
            }
            .font(.callout)
        }
    }
}

private struct CaptureAboutView: View {
    let updates: UpdateModel
    private let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String

    var body: some View {
        VStack(spacing: 12) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .scaledToFit()
                .frame(width: 64, height: 64)
                .accessibilityHidden(true)
            Text("手柄截图")
                .font(.title.bold())
            if let version {
                Text("版本 \(version)")
                    .foregroundStyle(.secondary)
            }
            Text("使用 Switch Pro 手柄的截图键截取 Mac 显示器画面。")
                .multilineTextAlignment(.center)
                .padding(.top, 4)
            Link(destination: UpdateModel.releasesURL) {
                Label("GitHub", systemImage: "link")
            }
            .font(.callout)
            .foregroundStyle(.blue)
            VStack(spacing: 12) {
                Divider()
                SoftwareUpdateSettings(updates: updates)
            }
            .frame(maxWidth: 360)
            .padding(.top, 6)
        }
        .padding(24)
        .frame(maxWidth: .infinity)
    }
}
