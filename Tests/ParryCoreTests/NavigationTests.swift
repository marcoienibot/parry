import Testing
@testable import parry

@Test func settingsSearchIncludesResetHighlightOffAndSystemSettings() {
    #expect(Page.general.matches(L("resetAll")))
    #expect(Page.general.matches(L("reset")))
    #expect(Page.highlight.matches(L("off")))
    #expect(Page.permissions.matches(L("openSettings")))
}

@Test func settingsLinksTargetSeparatePrivacyPanes() {
    #expect(ReadingPermission.access.settingsURL.absoluteString ==
            "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
    #expect(ReadingPermission.screen.settingsURL.absoluteString ==
            "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
}

@Test @MainActor func settingsLinksRevealDestinationsHiddenBySearch() {
    let navigation = Navigation()
    let links: [(Page, String, Page)] = [
        (.permissions, "screen", .general),
        (.general, "hover", .permissions)
    ]
    for (source, term, destination) in links {
        navigation.page = source
        navigation.query = L(term)
        navigation.show(destination)
        #expect(navigation.page == destination)
        #expect(navigation.query.isEmpty)
        #expect(navigation.results.contains(destination))
    }
}

@Test @MainActor func settingsLinksKeepMatchingSearch() {
    let navigation = Navigation()
    let query = "  " + L("voice") + "  "
    navigation.query = query
    navigation.show(.voice)
    #expect(navigation.page == .voice)
    #expect(navigation.query == query)
    #expect(navigation.results.contains(.voice))
}
