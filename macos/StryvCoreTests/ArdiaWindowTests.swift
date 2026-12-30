import Testing
@testable import StryvCore

struct ArdiaWindowTests {
    private func window(incognito: Bool = false, others: Bool = false, address: String? = "https://www.example.com/a?b=c") -> ArdiaWindow {
        ArdiaWindow(isIncognito: incognito, hasIncognitoWindow: incognito || others, titles: ["Work", "Example"], address: address)
    }

    @Test func recognizesArdiaAsABrowser() {
        #expect(ActivityBrowser.isBrowser(bundleIdentifier: ArdiaWindow.bundleIdentifier))
    }

    @Test func neverTreatsAnIncognitoWindowAsRegular() {
        #expect(!window(incognito: true).isRegular(title: "Example"))
        #expect(!window(incognito: true).isRegular(title: nil))
    }

    @Test func needsAMatchingTitleWhileAnIncognitoWindowIsOpen() {
        #expect(window(others: true).isRegular(title: "Example"))
        #expect(!window(others: true).isRegular(title: "Something else"))
        #expect(!window(others: true).isRegular(title: nil))
        #expect(window().isRegular(title: "Something else"))
    }

    @Test func readsTheHostOnlyForTheMatchingWindow() {
        #expect(window().host(title: "Example") == "example.com")
        #expect(window().host(title: "Work") == "example.com")
        #expect(window().host(title: "Something else") == nil)
        #expect(window().host(title: "") == nil)
    }

    @Test(arguments: [nil, "", "ardia://settings", "file:///tmp/example.com", "about:blank"])
    func ignoresAddressesThatAreNotWebsites(_ address: String?) {
        #expect(window(address: address).host(title: "Example") == nil)
    }
}
