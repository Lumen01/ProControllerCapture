import AppKit
import SwiftUI

enum ClipboardContent {
    case image(NSImage)
    case text(String)
    case files([URL])
    case empty
    case unsupported

    init(pasteboard: NSPasteboard) {
        if let files = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !files.isEmpty {
            self = .files(files)
        } else if let image = NSImage(pasteboard: pasteboard) {
            self = .image(image)
        } else if let text = pasteboard.string(forType: .string) ?? pasteboard.string(forType: .URL) {
            self = .text(text)
        } else {
            self = pasteboard.types?.isEmpty == false ? .unsupported : .empty
        }
    }
}

struct ClipboardPreview: View {
    let content: ClipboardContent

    var body: some View {
        Group {
            switch content {
            case .image(let image):
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .accessibilityLabel("剪贴板图像")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(16)
            case .text(let text):
                ScrollView {
                    Text(verbatim: text)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                }
            case .files(let files):
                List(files, id: \.self) { file in
                    Label {
                        Text(verbatim: file.lastPathComponent)
                    } icon: {
                        Image(systemName: file.hasDirectoryPath ? "folder" : "doc")
                    }
                }
                .listStyle(.plain)
            case .empty:
                ContentUnavailableView("剪贴板为空", systemImage: "clipboard")
            case .unsupported:
                ContentUnavailableView("无法预览当前内容", systemImage: "clipboard")
            }
        }
        .frame(minWidth: 360, minHeight: 240)
    }
}
