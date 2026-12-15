import Testing
@testable import StryvCore

struct BrowserPrivacyTests {
    @Test(arguments: [
        "smart search field in a private window", "Incognito (2)", "InPrivate",
        "Private browsing info", "private-browsing-indicator-icon", "Private with Tor",
    ])
    func recognizesBrowserControls(_ label: String) {
        #expect(BrowserPrivacy.isPrivateControl(label))
    }

    @Test(arguments: [
        "Example — Private Browsing", "Example - Firefox (Private Browsing)",
        "Example, Private Browsing", "Private Browsing Is Locked", "Zen — Private Browsing",
    ])
    func recognizesBrowserWindowSuffixes(_ title: String) {
        #expect(BrowserPrivacy.isPrivateWindowTitle(title))
    }

    @Test(arguments: [
        "Search or enter address", "smart search field", "Incognito (FAQ)",
        "How to use incognito in Chrome", "Private Relay", "Open in New Private Window",
    ])
    func ignoresOrdinaryControlsAndPageTitles(_ label: String) {
        #expect(!BrowserPrivacy.isPrivateControl(label))
        #expect(!BrowserPrivacy.isPrivateWindowTitle(label))
    }
}
