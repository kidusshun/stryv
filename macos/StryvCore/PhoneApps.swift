import Foundation

/// Names and starter categories for iPhone and iPad apps, which Biome records only by bundle id.
public enum PhoneApps {
    /// Apple's apps and widely used App Store apps whose bundle ids don't spell their names.
    public static let knownNames: [String: String] = [
        "com.apple.mobilesafari": "Safari", "com.apple.MobileSMS": "Messages", "com.apple.mobilephone": "Phone",
        "com.apple.InCallService": "Phone", "com.apple.facetime": "FaceTime", "com.apple.mobilemail": "Mail",
        "com.apple.mobileslideshow": "Photos", "com.apple.camera": "Camera", "com.apple.Preferences": "Settings",
        "com.apple.mobilecal": "Calendar", "com.apple.mobilenotes": "Notes", "com.apple.reminders": "Reminders",
        "com.apple.Maps": "Maps", "com.apple.Music": "Music", "com.apple.podcasts": "Podcasts",
        "com.apple.tv": "TV", "com.apple.news": "News", "com.apple.stocks": "Stocks", "com.apple.weather": "Weather",
        "com.apple.mobiletimer": "Clock", "com.apple.calculator": "Calculator", "com.apple.AppStore": "App Store",
        "com.apple.iBooks": "Books", "com.apple.Health": "Health", "com.apple.Fitness": "Fitness",
        "com.apple.DocumentsApp": "Files", "com.apple.shortcuts": "Shortcuts", "com.apple.Passbook": "Wallet",
        "com.apple.findmy": "Find My", "com.apple.MobileAddressBook": "Contacts", "com.apple.VoiceMemos": "Voice Memos",
        "com.apple.Home": "Home", "com.apple.Translate": "Translate", "com.apple.journal": "Journal",
        "com.apple.freeform": "Freeform", "com.apple.Bridge": "Watch", "com.apple.mobileme.fmip1": "Find My iPhone",
        "com.apple.Magnifier": "Magnifier", "com.apple.measure": "Measure", "com.apple.compass": "Compass",
        "com.apple.Keynote": "Keynote", "com.apple.Pages": "Pages", "com.apple.Numbers": "Numbers",
        "com.apple.supportapp": "Apple Support", "com.apple.store.Jolly": "Apple Store", "com.apple.Passwords": "Passwords",
        "com.apple.ScreenTimeAgent": "Screen Time", "com.apple.PassbookUIService": "Wallet",
        "com.burbn.instagram": "Instagram", "com.zhiliaoapp.musically": "TikTok", "com.ss.iphone.ugc.Ame": "TikTok",
        "com.atebits.Tweetie2": "X", "com.google.ios.youtube": "YouTube", "com.google.ios.youtubemusic": "YouTube Music",
        "com.facebook.Facebook": "Facebook", "com.facebook.Messenger": "Messenger", "net.whatsapp.WhatsApp": "WhatsApp",
        "net.whatsapp.WhatsAppSMB": "WhatsApp Business", "ph.telegra.Telegraph": "Telegram",
        "org.whispersystems.signal": "Signal", "com.toyopagroup.picaboo": "Snapchat", "com.reddit.Reddit": "Reddit",
        "pinterest": "Pinterest", "com.hammerandchisel.discord": "Discord", "com.linkedin.LinkedIn": "LinkedIn",
        "com.spotify.client": "Spotify", "com.netflix.Netflix": "Netflix", "com.amazon.aiv.AIVApp": "Prime Video",
        "com.disney.disneyplus": "Disney+", "tv.twitch": "Twitch", "com.google.chrome.ios": "Chrome",
        "com.google.Gmail": "Gmail", "com.google.Maps": "Google Maps", "com.google.GoogleMobile": "Google",
        "com.google.photos": "Google Photos", "com.google.Drive": "Google Drive", "com.google.calendar": "Google Calendar",
        "com.tinyspeck.chatlyio": "Slack", "com.microsoft.Office.Outlook": "Outlook", "com.microsoft.skype.teams": "Teams",
        "us.zoom.videomeetings": "Zoom", "notion.id": "Notion", "com.figma.FigmaMirror": "Figma",
        "com.openai.chat": "ChatGPT", "com.anthropic.claude": "Claude", "com.duolingo.DuolingoMobile": "Duolingo",
        "com.ubercab.UberClient": "Uber", "com.ubercab.UberEats": "Uber Eats", "com.airbnb.app": "Airbnb",
        "com.amazon.Amazon": "Amazon", "com.vitalsource.bookshelf": "Bookshelf", "com.medium.reader": "Medium",
        "com.substack.app": "Substack", "com.bereal.ft": "BeReal", "com.cardify.tinder": "Tinder",
        "com.bumble.app": "Bumble", "co.hinge.mobile.ios": "Hinge", "com.github.stormbreaker.prod": "GitHub",
        "com.squareup.cash": "Cash App", "com.venmo.touch.v2": "Venmo", "com.paypal.ppclient.touch": "PayPal",
        "com.strava.stravaride": "Strava", "com.nike.nikeplus-gps": "Nike Run Club", "com.cronometer.Cronometer": "Cronometer",
        "com.burbn.barcelona": "Threads", "xyz.blueskyweb.app": "Bluesky", "com.kik.chat": "Kik",
        "com.viber": "Viber", "jp.naver.line": "LINE", "com.tencent.xin": "WeChat",
    ]

    /// A name from the table, or one guessed from the bundle id: "com.example.PhotoBooth" → "Photo Booth".
    public static func name(for bundleIdentifier: String) -> String {
        if let known = knownNames[bundleIdentifier] { return known }
        return guessedName(for: bundleIdentifier)
    }

    public static func isKnown(_ bundleIdentifier: String) -> Bool {
        knownNames[bundleIdentifier] != nil
    }

    static func guessedName(for bundleIdentifier: String) -> String {
        let ignored: Set<String> = ["ios", "iphone", "ipad", "app", "mobile", "client", "prod", "release", "free"]
        let parts = bundleIdentifier.split(separator: ".").map(String.init)
        let candidate = parts.dropFirst(parts.count > 2 ? 2 : 1).reversed().first { !ignored.contains($0.lowercased()) }
            ?? parts.last ?? bundleIdentifier
        // Split camel case and separators, then capitalize each word.
        var words: [String] = []
        var word = ""
        let characters = Array(candidate)
        for (index, character) in characters.enumerated() {
            if character == "-" || character == "_" {
                if !word.isEmpty { words.append(word) }
                word = ""
                continue
            }
            let startsWord = character.isUppercase && index > 0 && !word.isEmpty
                && (characters[index - 1].isLowercase || (index + 1 < characters.count && characters[index + 1].isLowercase))
            if startsWord {
                words.append(word)
                word = ""
            }
            word.append(character)
        }
        if !word.isEmpty { words.append(word) }
        let name = words.map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
        return name.isEmpty ? bundleIdentifier : name
    }

    /// Starter rules for common iPhone apps, added when iPhone activity is turned on. Rules for a
    /// category the user has removed are skipped.
    public static func starterRules(categories: [ActivityCategory], browsingCategoryID: String?) -> [ActivityRule] {
        let existing = Set(categories.map(\.id))
        let entries: [(String, String, String)] = [
            ("com.burbn.instagram", "Instagram", "entertainment"),
            ("com.zhiliaoapp.musically", "TikTok", "entertainment"),
            ("com.google.ios.youtube", "YouTube", "entertainment"),
            ("com.atebits.Tweetie2", "X", "entertainment"),
            ("com.reddit.Reddit", "Reddit", "entertainment"),
            ("com.toyopagroup.picaboo", "Snapchat", "entertainment"),
            ("com.facebook.Facebook", "Facebook", "entertainment"),
            ("com.netflix.Netflix", "Netflix", "entertainment"),
            ("com.apple.MobileSMS", "Messages", "communication"),
            ("com.apple.mobilephone", "Phone", "communication"),
            ("com.apple.InCallService", "Phone calls", "communication"),
            ("com.apple.facetime", "FaceTime", "communication"),
            ("com.apple.mobilemail", "Mail", "communication"),
            ("net.whatsapp.WhatsApp", "WhatsApp", "communication"),
            ("ph.telegra.Telegraph", "Telegram", "communication"),
            ("com.tinyspeck.chatlyio", "Slack", "communication"),
            ("com.apple.mobileslideshow", "Photos", "personal"),
            ("com.apple.camera", "Camera", "personal"),
        ]
        var rules = entries.compactMap { bundle, name, categoryID -> ActivityRule? in
            guard existing.contains(categoryID) else { return nil }
            return ActivityRule(
                id: "iphone-\(bundle)", name: "\(name) on iPhone", field: .bundleIdentifier,
                pattern: bundle, categoryID: categoryID
            )
        }
        if let browsingCategoryID {
            rules.append(ActivityRule(
                id: "iphone-com.apple.mobilesafari", name: "Safari on iPhone", field: .bundleIdentifier,
                pattern: "com.apple.mobilesafari", categoryID: browsingCategoryID
            ))
        }
        return rules
    }
}
