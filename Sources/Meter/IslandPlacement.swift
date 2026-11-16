import AppKit
import CoreGraphics

enum IslandAnchor: String, CaseIterable, Identifiable {
    case upperLeft = "Upper left", top = "Top center", upperRight = "Upper right"
    case left = "Middle left", right = "Middle right"
    case lowerLeft = "Bottom left", bottom = "Bottom center", lowerRight = "Bottom right"

    var id: Self { self }

    private var horizontal: CGFloat {
        switch self {
        case .upperLeft, .left, .lowerLeft: return 0
        case .top, .bottom: return 0.5
        case .upperRight, .right, .lowerRight: return 1
        }
    }

    private var vertical: CGFloat {
        switch self {
        case .upperLeft, .top, .upperRight: return 1
        case .left, .right: return 0.5
        case .lowerLeft, .bottom, .lowerRight: return 0
        }
    }

    var prefersVertical: Bool { horizontal != 0.5 }

    func frame(size: CGSize, in visible: CGRect) -> CGRect {
        let area = visible.insetBy(dx: 7, dy: 7)
        let width = min(size.width, max(1, area.width))
        let height = min(size.height, max(1, area.height))
        return CGRect(x: area.minX + (area.width - width) * horizontal,
                      y: area.minY + (area.height - height) * vertical,
                      width: width, height: height)
    }
}

enum PillOrientation: String, CaseIterable, Identifiable {
    case automatic = "Automatic", horizontal = "Horizontal", vertical = "Vertical"
    var id: Self { self }
}

struct IslandDisplay: Identifiable, Equatable {
    let id: String
    let name: String
}

extension NSScreen {
    var meterDisplayID: String {
        guard let number = deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
            return localizedName
        }
        if let uuid = CGDisplayCreateUUIDFromDisplayID(number.uint32Value)?.takeRetainedValue() {
            return CFUUIDCreateString(nil, uuid) as String
        }
        return number.stringValue
    }
}
