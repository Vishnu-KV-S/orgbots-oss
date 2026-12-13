import Foundation
import UIKit

/// What the app shares with its extensions (the notification service, the Live
/// Activities) through their App Group: the agents' faces, as the app last drew them,
/// so a notification and a Live Activity show the agent the person knows.
nonisolated enum SharedSpace {
    static let group = "group.dev.orgbots.app"

    private static var faces: URL? {
        guard let root = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else { return nil }
        let dir = root.appendingPathComponent("faces", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func faceURL(_ botId: String) -> URL? {
        // An agent's id is a UUID: never a path of anyone's choosing.
        guard UUID(uuidString: botId) != nil else { return nil }
        return faces?.appendingPathComponent("\(botId.lowercased()).png")
    }

    /// The colour of an agent's body (its "brand" on a Live Activity), as `#rrggbb`.
    private static var shared: UserDefaults? { UserDefaults(suiteName: group) }
    static func tint(_ botId: String) -> String? { shared?.string(forKey: "tint.\(botId.lowercased())") }
    static func saveTint(_ hex: String, botId: String) {
        guard UUID(uuidString: botId) != nil, hex.hasPrefix("#"), hex.count == 7 else { return }
        shared?.set(hex, forKey: "tint.\(botId.lowercased())")
    }

    /// A face kept small enough to show (one saved before faces were made small is
    /// drawn again).
    static func hasFace(_ botId: String) -> Bool {
        guard let url = faceURL(botId), let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize
        else { return false }
        return size < 150_000
    }

    static func face(_ botId: String) -> UIImage? {
        faceURL(botId).flatMap { try? Data(contentsOf: $0) }.flatMap(UIImage.init(data:))
    }

    /// Small enough for a Live Activity (which has little memory) and a notification.
    private static func small(_ image: UIImage, side: CGFloat = 160) -> UIImage {
        guard max(image.size.width, image.size.height) > side else { return image }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { _ in
            image.draw(in: CGRect(x: 0, y: 0, width: side, height: side))
        }
    }

    /// Keep an agent's face, at most once a day (the app draws heads often).
    static func saveFace(_ image: UIImage, botId: String, replace: Bool = false) {
        guard let url = faceURL(botId) else { return }
        if !replace, hasFace(botId), let made = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
           Date.now.timeIntervalSince(made) < 24 * 3600 { return }
        guard let png = small(image).pngData() else { return }
        try? png.write(to: url, options: .atomic)
    }
}
