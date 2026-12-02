import CoreTransferable
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

struct ClipboardScreenshot: Identifiable, Transferable {
    let id = UUID()
    let capturedAt: Date
    let png: Data

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .png) { $0.png }
    }
}

struct ClipboardHistoryView: View {
    let model: CaptureModel
    @State private var selection: ClipboardScreenshot.ID?
    @State private var copied: Bool?

    private var selectedScreenshot: ClipboardScreenshot? {
        model.clipboardScreenshots.first { $0.id == selection }
    }

    var body: some View {
        Group {
            if model.clipboardScreenshots.isEmpty {
                ContentUnavailableView(
                    "暂无剪贴板截图",
                    systemImage: "clipboard",
                    description: Text("选择「仅剪贴板」或「文件和剪贴板」，再按下手柄截图键。")
                )
            } else {
                HSplitView {
                    List(model.clipboardScreenshots, selection: $selection) { screenshot in
                        HStack(spacing: 10) {
                            ScreenshotPreview(png: screenshot.png, maxPixelSize: 160)
                                .frame(width: 72, height: 44)
                                .background(.quaternary, in: .rect(cornerRadius: 4))
                                .accessibilityHidden(true)
                            Text(screenshot.capturedAt, format: .dateTime.month().day().hour().minute().second())
                        }
                        .padding(.vertical, 3)
                        .tag(screenshot.id)
                    }
                    .listStyle(.sidebar)
                    .frame(minWidth: 205, idealWidth: 235, maxWidth: 295)

                    preview
                        .frame(minWidth: 340)
                }
            }
        }
        .frame(minWidth: 570, minHeight: 330)
        .onChange(of: model.clipboardScreenshots.map(\.id), initial: true) { _, ids in
            if selection.map(ids.contains) != true {
                selection = ids.first
            }
        }
        .onChange(of: selection) { copied = nil }
    }

    @ViewBuilder
    private var preview: some View {
        if let screenshot = selectedScreenshot {
            VStack(spacing: 0) {
                ScreenshotPreview(png: screenshot.png, maxPixelSize: 1600)
                    .id(screenshot.id)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("截图预览")
                    .draggable(screenshot)
                    .padding(16)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                Divider()
                HStack {
                    if let copied {
                        Text(copied ? "已复制，可粘贴到其他应用。" : "无法复制截图。")
                            .foregroundStyle(copied ? Color.secondary : Color.red)
                    }
                    Spacer()
                    Button("复制图片", systemImage: "doc.on.doc") {
                        copied = copyCapturePNG(screenshot.png, to: .general)
                    }
                }
                .padding(12)
            }
        } else {
            ContentUnavailableView("请选择截图", systemImage: "photo")
        }
    }
}

private struct ScreenshotPreview: View {
    let png: Data
    let maxPixelSize: Int
    @State private var image: CGImage?

    var body: some View {
        Group {
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .scaledToFit()
            } else {
                Image(systemName: "photo")
                    .foregroundStyle(.secondary)
            }
        }
        .task {
            image = await makeScreenshotPreview(from: png, maxPixelSize: maxPixelSize)
        }
    }
}

@concurrent private func makeScreenshotPreview(from png: Data, maxPixelSize: Int) async -> CGImage? {
    guard let source = CGImageSourceCreateWithData(png as CFData, nil) else { return nil }
    let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
    ]
    return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
}
