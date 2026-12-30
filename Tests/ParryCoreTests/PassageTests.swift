import AppKit
import Carbon.HIToolbox
import ParryCore
import Testing
@testable import parry

@Test func highlightsUseExactOffsetsAndNeverSpillIntoHiddenText() {
    let a = TextBox(range: NSRange(location: 0, length: 3), rect: CGRect(x: 0, y: 1, width: 15, height: 15))
    let b = TextBox(range: NSRange(location: 4, length: 4), rect: CGRect(x: 20, y: 1, width: 20, height: 15))
    let line = TextBox(range: NSRange(location: 0, length: 8), rect: a.rect.union(b.rect))
    let passage = Passage(text: "one bird\nsoars", words: [a, b], lines: [line], isSelection: true)
    #expect(passage.bounds(for: b.range, scope: .word) == b.rect)
    #expect(passage.bounds(for: b.range, scope: .line) == line.rect)
    #expect(passage.bounds(for: b.range, scope: .off) == nil)
    #expect(passage.bounds(for: NSRange(location: 9, length: 5), scope: .line) == nil)
    #expect(passage.bounds(for: NSRange(location: NSNotFound, length: 0), scope: .word) == nil)
    let label = Passage(text: "one bird", lines: [line])
    #expect(label.bounds(for: a.range, scope: .word) == line.rect)
}

@Test func highlightsFallBackToTheMatchingLineWhenOnlySomeWordBoundsAreMissing() {
    let first = TextBox(range: NSRange(location: 0, length: 3), rect: CGRect(x: 0, y: 0, width: 20, height: 15))
    let second = TextBox(range: NSRange(location: 4, length: 10), rect: CGRect(x: 0, y: 20, width: 70, height: 15))
    let last = TextBox(range: NSRange(location: 9, length: 5), rect: CGRect(x: 30, y: 20, width: 40, height: 15))
    let passage = Passage(text: "one\nbird soars", words: [first, last], lines: [first, second])
    let missing = NSRange(location: 4, length: 4)
    #expect(passage.bounds(for: missing, scope: .word) == second.rect)
    #expect(passage.bounds(for: last.range, scope: .word) == last.rect)
    #expect(passage.bounds(for: missing, scope: .off) == nil)
    #expect(passage.bounds(for: NSRange(location: 3, length: 1), scope: .word) == nil)
}

@Test func highlightsCoverEveryWordInTheSpokenRange() {
    let boxes = (0..<3).map { TextBox(range: NSRange(location: $0 * 2, length: 2), rect: CGRect(x: $0 * 30, y: 0, width: 30, height: 15)) }
    let passage = Passage(text: "散歩行き天気", words: boxes)
    #expect(passage.bounds(for: boxes[1].range, scope: .word) == boxes[1].rect)
    #expect(passage.bounds(for: NSRange(location: 0, length: 4), scope: .word) == CGRect(x: 0, y: 0, width: 60, height: 15))
}

@Test func highlightsInAnImageStayOnOneOfItsLines() {
    let boxes = [CGRect(x: 60, y: 0, width: 30, height: 15), CGRect(x: 0, y: 20, width: 30, height: 15)]
    let lines = [CGRect(x: 0, y: 0, width: 90, height: 15), CGRect(x: 0, y: 20, width: 70, height: 15)]
    let passage = Passage(text: "散歩\n行き天気", words: zip([0, 3], boxes).map { TextBox(range: NSRange(location: $0, length: 2), rect: $1) },
                          lines: [TextBox(range: NSRange(location: 0, length: 2), rect: lines[0]),
                                  TextBox(range: NSRange(location: 3, length: 4), rect: lines[1])])
    let both = NSRange(location: 0, length: 5)
    #expect(passage.bounds(for: both, scope: .word) == boxes[0])
    #expect(passage.bounds(for: both, scope: .line) == lines[0])
    #expect(passage.bounds(for: NSRange(location: 5, length: 2), scope: .line) == lines[1])
}

@Test func dwellFiltersJitterAndDoesNotRepeatTheSameLine() {
    var dwell = Dwell()
    #expect((dwell.moved(to: CGPoint(x: -120, y: 37))) == true)
    #expect((!dwell.moved(to: CGPoint(x: -118, y: 36))) == true)
    let line = TextBox(range: NSRange(location: 0, length: 8), rect: CGRect(x: -150, y: 30, width: 100, height: 16))
    dwell.remember(Passage(text: "one bird", lines: [line]))
    #expect((!dwell.moved(to: CGPoint(x: -63, y: 45))) == true)
    #expect((dwell.moved(to: CGPoint(x: -75, y: 60))) == true)
    #expect((dwell.moved(to: CGPoint(x: -110, y: 36))) == true)
}

@Test func dwellReadsNothingWhereTheBannerWasUntilThePointerLeaves() {
    var dwell = Dwell()
    let line = Passage(text: "one bird", lines: [TextBox(range: NSRange(location: 0, length: 8), rect: CGRect(x: 0, y: 30, width: 900, height: 16))])
    dwell.silence(CGRect(x: 100, y: 20, width: 300, height: 50))
    for x in [200.0, 210, 390] {
        #expect((dwell.moved(to: CGPoint(x: x, y: 40))) == true)
        #expect((dwell.remember(line)) == false)
    }
    #expect((dwell.moved(to: CGPoint(x: 420, y: 40))) == true)
    #expect((dwell.remember(line)) == true)
}

@Test func preferencesSurviveSwitchesAndRejectDamagedSettings() {
    let store = TestDefaults()
    var p = Preferences()
    p.hover = true
    p.startReadingFrom = .line
    p.voices["kokoro"] = "35"
    p.provider = .system
    p.voices["system"] = "example"
    p.style = .underline
    p.tint = Tint(0.1, 0.4, 0.8)
    p.save(to: store)
    #expect(Preferences.load(from: store) == p)
    p.speed = 100
    p.opacity = -1
    p.lineOpacity = 7
    p.save(to: store)
    #expect(Preferences.load(from: store).speed == 1.6)
    #expect(Preferences.load(from: store).opacity == 0.1)
    #expect(Preferences.load(from: store).lineOpacity == 1)
    store.set(Data("invalid".utf8), forKey: "reading")
    #expect(Preferences.load(from: store) == Preferences())
}

@Test func readingStartsAtTheWordByDefaultAndOnUpgrade() {
    let store = TestDefaults()
    #expect(Preferences().startReadingFrom == .word)
    for json in [#"{"scope":"off"}"#, #"{"scope":"off","startReadingFrom":"invalid"}"#] {
        store.set(Data(json.utf8), forKey: "reading")
        let preferences = Preferences.load(from: store)
        #expect(preferences.startReadingFrom == .word)
        #expect(preferences.scope == .off)
    }
}

@Test @MainActor func shortcutRequiresMoreThanShift() throws {
    func shortcut(_ flags: NSEvent.ModifierFlags) throws -> Shortcut? {
        let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
            timestamp: 0, windowNumber: 0, context: nil, characters: "r", charactersIgnoringModifiers: "r",
            isARepeat: false, keyCode: UInt16(kVK_ANSI_R)))
        return Shortcut(event: event)
    }
    #expect(try shortcut([]) == nil)
    #expect(try shortcut(.shift) == nil)
    #expect(try shortcut([.option, .command]) == .standard)
}

let resources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().appendingPathComponent("Resources")

func translationTable(_ language: String, _ name: String = "Localizable") throws -> [String: String] {
    let data = try Data(contentsOf: resources.appendingPathComponent("\(language).lproj/\(name).strings"))
    return try #require(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: String])
}

/// The first letter sets the direction of a text. Put \U200F in front of a text that begins with a name in Latin letters.
@Test func rightToLeftTextsStartOnTheRight() throws {
    func line(_ text: String) -> CTLine { CTLineCreateWithAttributedString(NSAttributedString(string: text)) }
    for language in ["ar", "fa", "he", "ur"] {
        let table = try translationTable(language)
        for (key, text) in try table.merging(translationTable(language, "ServicesMenu"), uniquingKeysWith: { $1 }) {
            let start = CTLineGetOffsetForStringIndex(line(text.replacingOccurrences(of: "%@", with: "Safari")), 0, nil)
            #expect(start > 0, "\(language) \(key)")
        }
        let status = MenuStatus(reading: false, recording: false, accessWarning: table["missing"], shortcut: "⌥⌘R", feedback: nil)
        let tip = "\u{200F}" + status.toolTip, end = tip.utf16.count
        let keys = (end - 3..<end).map { CTLineGetOffsetForStringIndex(line(tip), $0, nil) }
        #expect(keys == keys.sorted(), "\(language) \(keys)")
    }
}

@Test func translationTablesCoverEverySetting() throws {
    let folders = try FileManager.default.contentsOfDirectory(at: resources, includingPropertiesForKeys: nil)
        .filter { $0.pathExtension == "lproj" }
    let base = try translationTable("en")
    #expect(Set(folders.map { $0.lastPathComponent.split(separator: "-").first! }).count >= 50)
    let names = ["GitHub", "Kokoro", "Siri"]
    for page in Page.allCases { #expect(page.terms.filter { base[$0] == nil && !names.contains($0) } == []) }
    for folder in folders {
        let translation = try translationTable(folder.deletingPathExtension().lastPathComponent)
        #expect(Set(translation.keys) == Set(base.keys))
        #expect(translation.values.allSatisfy { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
        for key in ["updateAvailable", "appAccess", "appAccessSteps", "useVoice"] {
            let format = try #require(translation[key])
            #expect(format.components(separatedBy: "%@").count == 2)
            #expect(!format.replacingOccurrences(of: "%@", with: "").contains("%"))
        }
        #expect(try ["%1$@", "%2$@"].allSatisfy(#require(translation["step"]).contains), "\(folder.lastPathComponent)")
        if folder.lastPathComponent != "en.lproj" {
            #expect(translation["sample"] != base["sample"])
        }
    }
}

/// Without a translation or a method of that name, macOS says nothing.
@Test @MainActor func theServiceHasANameInEveryLanguageAndAMethod() throws {
    let data = try Data(contentsOf: resources.appendingPathComponent("Info.plist"))
    let info = try #require(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
    let service = try #require((info["NSServices"] as? [[String: Any]])?.first)
    #expect(AppDelegate.instancesRespond(to: Selector(try #require(service["NSMessage"] as? String) + ":userData:error:")))
    let name = try #require((service["NSMenuItem"] as? [String: String])?["default"])
    let folders = try FileManager.default.contentsOfDirectory(at: resources, includingPropertiesForKeys: nil)
        .filter { $0.pathExtension == "lproj" }
    for language in folders.map({ $0.deletingPathExtension().lastPathComponent }) {
        let table = try translationTable(language, "ServicesMenu"), title = try #require(table[name], "\(language)")
        #expect(table.count == 1 && title.contains("parry") && (title == name) == (language == "en"), "\(language)")
    }
}
