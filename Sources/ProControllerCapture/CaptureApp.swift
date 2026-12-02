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
    @State private var clipboardContent: ClipboardContent = .empty

    var body: some Scene {
        Window("手柄截图", id: "settings") {
            CaptureWindow(model: model, selectedTab: $selectedTab, clipboardContent: $clipboardContent, appDelegate: appDelegate)
        }
        .defaultLaunchBehavior(.presented)
        .windowResizability(.contentSize)

        Window("剪贴板", id: "clipboard") {
            ClipboardPreview(content: clipboardContent)
                .onAppear { NSApp.setActivationPolicy(.regular) }
                .onDisappear { clipboardContent = .empty }
        }
        .defaultSize(width: 640, height: 480)
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)
        .commandsRemoved()
    }
}

private struct CaptureWindow: View {
    @Environment(\.openWindow) private var openWindow
    let model: CaptureModel
    @Binding var selectedTab: CaptureTab
    @Binding var clipboardContent: ClipboardContent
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
            appDelegate.installMenu(model: model) { [selection = $selectedTab, clipboard = $clipboardContent, openWindow] target in
                let windowID: String
                switch target {
                case .main(let tab):
                    selection.wrappedValue = tab
                    windowID = "settings"
                case .clipboard:
                    clipboard.wrappedValue = ClipboardContent(pasteboard: .general)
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

    func applicationDidFinishLaunching(_ notification: Notification) {
        updates.scheduleAutomaticChecks()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        sender.setActivationPolicy(.accessory)
        return false
    }

    func installMenu(model: CaptureModel, show: @escaping (CaptureMenuWindow) -> Void) {
        guard statusItem == nil else { return }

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
            let description = captureEnabled ? "手柄截图已启用" : "手柄截图已停用"
            let button = statusItem?.button
            button?.image = CaptureStatusIcon.image(captureEnabled: captureEnabled)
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
        Button(action: model.selectDirectory) { Label("选择保存目录…", systemImage: "folder") }
        Menu {
            Button(action: model.openDirectory) { Label("截图目录", systemImage: "folder") }
            Button { show(.clipboard) } label: { Label("剪贴板", systemImage: "clipboard") }
        } label: {
            Label("打开", systemImage: "folder.fill")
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
                        Text("截图目录")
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
                    if let name = result.fileName {
                        LabeledContent("已保存", value: name)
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
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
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
