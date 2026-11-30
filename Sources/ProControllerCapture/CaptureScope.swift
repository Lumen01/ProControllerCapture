import CoreGraphics

enum CaptureScope: String, CaseIterable {
    case activeDisplay
    case allDisplays

    var title: String {
        switch self {
        case .activeDisplay: "当前活动显示器"
        case .allDisplays: "所有显示器"
        }
    }

    var explanation: String {
        switch self {
        case .activeDisplay: "截取前台窗口所在的屏幕。没有活动窗口时，按指针位置确定。"
        case .allDisplays: "按系统中的显示器排列合成一张截图。"
        }
    }

    func bounds(displays: [CGRect], frontWindow: CGRect?, pointer: CGPoint?) -> CGRect? {
        guard let first = displays.first else { return nil }
        if self == .allDisplays {
            return displays.dropFirst().reduce(first) { $0.union($1) }
        }
        if displays.count == 1 { return first }

        if let frontWindow {
            let overlaps = displays.map { display in
                let intersection = display.intersection(frontWindow)
                let area = intersection.isEmpty ? 0 : intersection.width * intersection.height
                return (display: display, area: area)
            }
            if let largest = overlaps.max(by: { $0.area < $1.area }), largest.area > 0 {
                return largest.display
            }
        }

        return pointer.flatMap { point in displays.first { $0.contains(point) } }
    }
}
