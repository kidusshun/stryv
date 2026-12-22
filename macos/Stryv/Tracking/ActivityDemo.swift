import Foundation
import StryvCore

enum ActivityDemo {
    static let lookbackDays = 13

    private struct Block {
        let start: (Int, Int)
        let minutes: Int
        let app: String
        let title: String?
        let host: String?
        let category: String
        let bundle: String

        init(
            _ hour: Int, _ minute: Int, _ minutes: Int, _ app: String, _ category: String,
            _ bundle: String = "", title: String? = nil, host: String? = nil
        ) {
            start = (hour, minute)
            self.minutes = minutes
            self.app = app
            self.title = title
            self.host = host
            self.category = category
            self.bundle = bundle
        }
    }

    private static let sampleDay = [
        Block(8, 15, 40, "Notion", "work", "notion.id", title: "Weekly plan"),
        Block(9, 0, 72, "Xcode", "work", "com.apple.dt.Xcode", title: "Stryv — Activity tracking"),
        Block(10, 12, 23, "Break", ActivityDefaults.breakID),
        Block(10, 35, 52, "Figma", "creative", "com.figma.Desktop", title: "Dashboard explorations"),
        Block(11, 28, 12, "Slack", "communication", "com.tinyspeck.slackmacgap", title: "#design-feedback | Studio"),
        Block(11, 42, 13, "Slack", "communication", "com.tinyspeck.slackmacgap", title: "Riley Chen | Studio"),
        Block(11, 58, 35, "Safari", "learning", "com.apple.Safari", title: "SwiftUI layout", host: "developer.apple.com"),
        Block(12, 33, 53, "Break", ActivityDefaults.breakID),
        Block(13, 26, 64, "Xcode", "work", "com.apple.dt.Xcode", title: "Stryv — Calendar"),
        Block(14, 31, 26, "Mail", "communication", "com.apple.mail", title: "Inbox"),
        Block(15, 2, 34, "Figma", "creative", "com.figma.Desktop", title: "Color and type"),
        Block(15, 38, 12, "Safari", "entertainment", "com.apple.Safari", title: "A Quiet Walk Through Kyoto — YouTube", host: "youtube.com"),
        Block(15, 51, 8, "Chrome", "entertainment", "com.google.Chrome", title: "Making Better Espresso at Home — YouTube", host: "youtube.com"),
        Block(16, 0, 4, "Safari", "entertainment", "com.apple.Safari", host: "youtube.com"),
        Block(16, 9, 39, "Safari", "work", "com.apple.Safari", title: "Pull requests", host: "github.com"),
        Block(16, 52, 26, "Photos", "personal", "com.apple.Photos", title: "Favorites"),
        Block(17, 18, 8, "Zen", ActivityDefaults.uncategorizedID, "app.zen-browser.zen", host: "example.org"),
        Block(17, 26, 6, "Terminal", ActivityDefaults.uncategorizedID, "com.apple.Terminal"),
        Block(17, 32, 4, "Safari", ActivityDefaults.uncategorizedID, "com.apple.Safari", host: "example.org"),
        Block(17, 36, 3, "Calculator", ActivityDefaults.uncategorizedID, "com.apple.calculator"),
    ]

    static let phoneDeviceID = "demo-iphone"

    /// iPhone use: mornings and evenings off the Mac, and a few checks during work.
    private static let samplePhone = [
        Block(7, 20, 18, "Instagram", "entertainment", "com.burbn.instagram"),
        Block(7, 40, 9, "Messages", "communication", "com.apple.MobileSMS"),
        Block(7, 52, 14, "Safari", "browsing", "com.apple.mobilesafari"),
        Block(10, 14, 11, "TikTok", "entertainment", "com.zhiliaoapp.musically"),
        Block(10, 26, 6, "WhatsApp", "communication", "net.whatsapp.WhatsApp"),
        Block(12, 40, 25, "YouTube", "entertainment", "com.google.ios.youtube"),
        Block(14, 50, 4, "Messages", "communication", "com.apple.MobileSMS"),
        Block(18, 5, 32, "Instagram", "entertainment", "com.burbn.instagram"),
        Block(18, 40, 7, "Maps", ActivityDefaults.uncategorizedID, "com.apple.Maps"),
        Block(21, 10, 41, "YouTube", "entertainment", "com.google.ios.youtube"),
    ]

    static func records(for interval: DateInterval, calendar: Calendar) -> [ActivityRecord] {
        let today = calendar.startOfDay(for: Date())
        guard let offset = calendar.dateComponents([.day], from: interval.start, to: today).day,
              (0...lookbackDays).contains(offset) else { return [] }
        let variation = offset % 7
        let blocks = sampleDay.dropFirst(variation * 2).dropLast(variation)
        let phone = samplePhone.dropFirst(variation % 3).enumerated().compactMap { index, block -> ActivityRecord? in
            guard let start = calendar.date(
                bySettingHour: block.start.0, minute: block.start.1, second: 0, of: interval.start
            ) else { return nil }
            return ActivityRecord(
                id: "demo-phone-\(offset)-\(index)", startedAt: start,
                endedAt: start.addingTimeInterval(Double(block.minutes * 60)),
                identity: ActivityIdentity(appName: block.app, bundleIdentifier: block.bundle),
                categoryID: block.category, deviceID: phoneDeviceID
            )
        }
        return phone + blocks.enumerated().compactMap { index, block in
            guard let start = calendar.date(
                bySettingHour: block.start.0, minute: block.start.1, second: 0, of: interval.start
            ) else { return nil }
            let identity = ActivityIdentity(
                appName: block.app, bundleIdentifier: block.bundle, windowTitle: block.title,
                domain: block.host, isBreak: block.category == ActivityDefaults.breakID
            )
            return ActivityRecord(
                id: "demo-\(offset)-\(index)", startedAt: start, endedAt: start.addingTimeInterval(Double(block.minutes * 60)),
                identity: identity, categoryID: block.category
            )
        }
    }
}
