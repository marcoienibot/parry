import Foundation
import Testing
@testable import parry

private func checkUpdate(installed: String = "1.2.9", tag: String = "v1.2.10", status: Int = 200,
                         draft: Bool = false, prerelease: Bool = false) async -> UpdateResult {
    await UpdateResult.check(installed: installed) { request in
        let url = try #require(request.url)
        #expect(url.absoluteString == "https://api.github.com/repos/marcoienibot/parry/releases/latest")
        #expect(request.httpMethod == "GET")
        #expect(request.httpBody == nil)
        let json = try JSONSerialization.data(withJSONObject: [
            "tag_name": tag, "draft": draft, "prerelease": prerelease, "html_url": "https://example.com"
        ])
        return (json, HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
}

@Test func updateCheckComparesNumericVersionsWithoutOfferingDowngrades() async {
    #expect(await checkUpdate() == .available("1.2.10"))
    #expect(await checkUpdate(tag: "v1.10.0") == .available("1.10.0"))
    #expect(await checkUpdate(tag: "v2.0.0") == .available("2.0.0"))
    #expect(await checkUpdate(tag: "v1.2.9") == .current)
    #expect(await checkUpdate(tag: "v1.2.8") == .current)
    #expect(await checkUpdate(tag: "v0.10.10") == .current)
}

@Test(arguments: ["", "1.2.10", "V1.2.10", "vv1.2.10", "v2", "v2.0", "v2.0.0.0", "v2..0", "v.2.0",
                  "v2.0.", "v2.-1.0", "v2.+1.0", "v2.01.0", "v2.0.0-beta", "v2.0.0\n", "v2.0.０",
                  "v2.0.18446744073709551616"])
func updateCheckRejectsMalformedTags(_ tag: String) async {
    #expect(await checkUpdate(tag: tag) == .failed)
}

@Test func updateCheckRequiresAPublishedReleaseAndValidResponse() async {
    #expect(await checkUpdate(draft: true) == .failed)
    #expect(await checkUpdate(prerelease: true) == .failed)
    #expect(await checkUpdate(status: 403) == .failed)
    #expect(await checkUpdate(status: 503) == .failed)
    let invalid = await UpdateResult.check(installed: "1.2.9") { request in
        (Data("{}".utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
    #expect(invalid == .failed)
    let offline = await UpdateResult.check(installed: "1.2.9") { _ in throw URLError(.notConnectedToInternet) }
    #expect(offline == .failed)
}

@Test func invalidInstalledVersionSkipsUpdateRequest() async {
    let result = await UpdateResult.check(installed: "v1.2.3") { _ in
        Issue.record("Unexpected request")
        throw URLError(.badURL)
    }
    #expect(result == .failed)
}

@Test func settingsSearchIncludesUpdatesAndSourceCode() {
    for key in ["version", "checkUpdates", "sourceCode", "GitHub"] {
        #expect(Page.general.matches(L(key)))
    }
}
