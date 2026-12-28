import Testing
@testable import StryvCore

struct BlockedPagesTests {
    private func page(_ domain: String?, in browser: String = "com.apple.Safari") -> ActivityIdentity {
        ActivityIdentity(appName: "Browser", bundleIdentifier: browser, domain: domain)
    }

    @Test func coversBlockedSitesAndTheirSubdomains() {
        let blocked = BlockedPages(domains: ["youtube.com"])
        #expect(blocked.covers(page("youtube.com")))
        #expect(blocked.covers(page("www.youtube.com")))
        #expect(blocked.covers(page("music.youtube.com")))
        #expect(!blocked.covers(page("notyoutube.com")))
        #expect(!blocked.covers(page(nil)))
    }

    @Test func leavesYouTubeStudioOpen() {
        let blocked = BlockedPages(domains: ["youtube.com"])
        #expect(!blocked.covers(page("studio.youtube.com")))
        #expect(blocked.covers(page("notstudio.youtube.com")))
        #expect(BlockState(domains: ["youtube.com"], startedAt: .now, endsAt: .now)
            .blockedDomain(covering: "studio.youtube.com") == nil)
    }

    @Test func coversAnErrorPageOnlyInTheBrowserBehindTheBlockedScreen() {
        let blocked = BlockedPages(domains: ["youtube.com"], coveredBrowser: "com.apple.Safari")
        #expect(blocked.covers(page(nil)))
        #expect(!blocked.covers(page(nil, in: "com.google.Chrome")))
        // Already moved to another site, even if the blocked screen hasn't closed yet.
        #expect(!blocked.covers(page("github.com")))
        #expect(!blocked.covers(.idle))
    }

    @Test func coversNothingWithoutABlock() {
        #expect(!BlockedPages().covers(page("youtube.com")))
        #expect(!BlockedPages(coveredBrowser: "com.apple.Safari").covers(page(nil)))
    }
}
