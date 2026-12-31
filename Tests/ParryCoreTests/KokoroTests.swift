import AppKit
import AVFoundation
import CryptoKit
import Testing
@testable import ParryCore
@testable import parry

/// Small stand-ins for the files upstream and in the app, and a helper that converts the model.
private struct Upstream {
    static let convert = #"""
        touch "$0.ran"
        grep -q load_model_format=ONNX "$resources/model.cfg" || exit 1
        echo "converted $(cat "$folder/model.ort")" > "$resources/mapped.ort"
        """#
    let helper: FakeHelper
    let installer: KokoroInstaller

    init(_ quality: KokoroQuality = .full, script: String = convert) throws {
        helper = try FakeHelper(script, installed: [])
        try Self.write(["model.cfg", "espeak-ng-data/lang/it"], to: helper.files.resources)
        let downloads = KokoroModel.of(quality).downloads.map {
            var content = Data($0.name.utf8)
            if $0.name == "voices.bin" { content.count = KokoroFiles.voicesSize }
            let checksum = SHA256.hash(data: content).map { String(format: "%02x", $0) }.joined()
            return KokoroModel.Download(path: $0.path, checksum: checksum, size: 1)
        }
        installer = KokoroInstaller(files: helper.files, quality: quality, model: KokoroModel(downloads: downloads))
    }

    /// Each file contains its own path. The voices have their real size.
    private static func write(_ paths: [String], to folder: URL) throws {
        for path in paths {
            let file = folder.appending(path: path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(path.utf8).write(to: file)
            if path == "voices.bin" { truncate(file.path, off_t(KokoroFiles.voicesSize)) }
        }
    }

    /// Installs copies of the files and returns the folder that it worked in.
    @discardableResult func install(change: (URL) async throws -> Void = { _ in }) async -> (staging: URL?, error: (any Error)?) {
        var staging: URL?
        do {
            try await installer.install { model, folder in
                staging = folder.deletingLastPathComponent()
                try Self.write(model.downloads.map(\.name), to: folder)
                try await change(folder)
            }
            return (staging, nil)
        } catch { return (staging, error) }
    }

    var hasConverted: Bool { FileManager.default.fileExists(atPath: helper.files.helper.path + ".ran") }
    var isInstalled: Bool { helper.files.isInstalled(installer.quality) }
    var folder: URL { helper.files.folder(for: installer.quality) }
}

@Test(arguments: [(KokoroQuality.full, "model.ort", "converted model.onnx\n"), (.compact, "model.int8.onnx", "model.int8.onnx")])
func kokoroInstallsOnlyTheChosenQualityAndOnlyOnce(quality: KokoroQuality, model: String, content: String) async throws {
    let upstream = try Upstream(quality), disk = FileManager.default
    defer { upstream.helper.remove() }
    let (staging, error) = await upstream.install()
    #expect(error == nil)
    #expect(try !disk.fileExists(atPath: #require(staging).path))
    #expect(upstream.hasConverted == (quality == .full))
    #expect(KokoroQuality.allCases.filter(upstream.helper.files.isInstalled) == [quality])
    #expect(try Set(disk.contentsOfDirectory(atPath: upstream.folder.path)) == [model, "voices.bin"])
    #expect(try String(contentsOf: upstream.folder.appending(path: model), encoding: .utf8) == content)
    // The app is signed, so its own settings have to stay as they are.
    #expect(try String(contentsOf: upstream.helper.files.resources.appending(path: "model.cfg"), encoding: .utf8) == "model.cfg")
    let again = await upstream.install { _ in Issue.record("Unexpected download") }
    #expect(again.error == nil && again.staging == nil)
}

@Test(arguments: ["voices.bin", "model.onnx", "missing", "offline", "conversion"])
func kokoroLeavesNothingBehindAfterAFailure(_ problem: String) async throws {
    let upstream = try Upstream(script: Upstream.convert + (problem == "conversion" ? "; exit 1" : ""))
    defer { upstream.helper.remove() }
    let (staging, error) = await upstream.install { folder in
        switch problem {
        case "voices.bin", "model.onnx": try Data("changed".utf8).write(to: folder.appending(path: problem))
        case "missing": try FileManager.default.removeItem(at: folder.appending(path: "model.onnx"))
        case "offline": throw URLError(.notConnectedToInternet)
        default: break
        }
    }
    #expect(error != nil)
    // The helper only sees files that were checked.
    #expect(upstream.hasConverted == (problem == "conversion"))
    #expect(try !FileManager.default.fileExists(atPath: #require(staging).path))
    #expect(!upstream.isInstalled)
}

@Test(.timeLimit(.minutes(1))) func kokoroCanBeCancelledUntilTheEndAndInstalledLater() async throws {
    // The last and longest step before the data moves into place. A crash would leave the same state.
    // This helper takes a moment to stop.
    let slow = """
        trap 'echo >> "$0.stops"; stopped=1' TERM
        touch "$0.converting"
        while [ -z "$stopped" ] && [ $((n += 1)) -lt 600 ]; do sleep 0.05; done
        for i in 1 2 3 4 5; do sleep 0.05; done
        exit 1
        """
    let upstream = try Upstream(script: slow)
    defer { upstream.helper.remove() }
    let installation = Task { await upstream.install() }
    try #require(try await eventually { FileManager.default.fileExists(atPath: upstream.helper.files.helper.path + ".converting") })
    #expect(!upstream.isInstalled)
    let started = ContinuousClock.now
    installation.cancel()
    let (staging, error) = await installation.value
    #expect(error != nil)
    #expect(ContinuousClock.now - started < .seconds(5))
    #expect(try !upstream.isInstalled && !FileManager.default.fileExists(atPath: #require(staging).path))
    let stops = try String(contentsOf: URL(filePath: upstream.helper.files.helper.path + ".stops"), encoding: .utf8)
    #expect(stops == "\n", "The helper was asked to stop \(stops.count) times")

    let script = try String(contentsOf: upstream.helper.files.helper, encoding: .utf8)
    try Data(script.replacing(slow, with: Upstream.convert).utf8).write(to: upstream.helper.files.helper)
    #expect(await upstream.install().error == nil)
    #expect(upstream.isInstalled)
}

@Test(.timeLimit(.minutes(1))) func kokoroCanBeCancelledRightBeforeTheHelperStarts() async throws {
    let upstream = try Upstream(script: "exec sleep 30")
    defer { upstream.helper.remove() }
    let started = ContinuousClock.now
    let installation = Task { await upstream.install { _ in withUnsafeCurrentTask { $0?.cancel() } } }
    #expect(await installation.value.error != nil && ContinuousClock.now - started < .seconds(5))
}

@Test(arguments: ["file", "link", "no files", "no model", "empty model", "short voices", "folder"])
func kokoroReplacesIncompleteData(_ found: String) async throws {
    let upstream = try Upstream(), disk = FileManager.default, model = upstream.folder.appending(path: "model.ort")
    defer { upstream.helper.remove() }
    try upstream.helper.install(.full)
    #expect(upstream.isInstalled)
    switch found {
    case "no model": try disk.removeItem(at: model)
    case "empty model": truncate(model.path, 0)
    case "short voices": truncate(upstream.folder.appending(path: "voices.bin").path, 1000)
    case "folder":
        try disk.removeItem(at: model)
        try disk.createDirectory(at: model, withIntermediateDirectories: false)
    default:
        try disk.removeItem(at: upstream.folder)
        if found == "file" { try Data([0]).write(to: upstream.folder) }
        if found == "link" { try disk.createSymbolicLink(at: upstream.folder, withDestinationURL: model) }
        if found == "no files" { try disk.createDirectory(at: upstream.folder, withIntermediateDirectories: false) }
    }
    #expect(!upstream.isInstalled)
    #expect(await upstream.install().error == nil)
    #expect(upstream.isInstalled)
}

private final class QuittingApplication: NSApplication {
    static var replies: [Bool] = []
    override func reply(toApplicationShouldTerminate shouldTerminate: Bool) { Self.replies.append(shouldTerminate) }
}

@Test @MainActor func quittingCancelsAnInstallationAndWaitsForIt() async throws {
    let kind: AnyClass = try #require(object_getClass(NSApplication.shared))
    object_setClass(NSApp, QuittingApplication.self)
    defer { object_setClass(NSApp, kind) }
    let helper = try FakeHelper("", installed: [])
    defer { helper.remove() }
    let app = AppDelegate(reader: Reader(store: TestDefaults(), speech: SpeechEngine(files: helper.files)))
    #expect(app.applicationShouldTerminate(NSApp) == .terminateNow)
    let (cleanup, finish) = AsyncStream.makeStream(of: Void.self)
    var isCancelled = false
    app.reader.kokoro.install { _, _ in
        do { try await Task.sleep(for: .seconds(60)) } catch { isCancelled = true }
        await Task { for await _ in cleanup {} }.value
    }
    #expect(app.applicationShouldTerminate(NSApp) == .terminateLater)
    #expect(try await eventually { isCancelled })
    #expect(QuittingApplication.replies.isEmpty)
    finish.finish()
    #expect(try await eventually { QuittingApplication.replies == [true] })
}

@Test @MainActor func theReadingPageOpensOnceForPeopleWhoUsedParryBefore() {
    _ = NSApplication.shared
    defer { NSWindow.removeFrame(usingName: "parrySettings") }
    /// The windows of the next launch, closed again
    func launch(_ store: TestDefaults, access: Bool = true) -> (Onboarding.Step?, Page?) {
        let app = AppDelegate(reader: Reader(store: store, checkAccess: { _ in access }), store: store)
        app.openFirstWindow()
        defer { (app.onboarding ?? app.settings)?.close() }
        return (app.onboarding?.progress.step, app.settings.map { _ in app.navigation.page })
    }
    let new = TestDefaults()
    #expect(launch(new) == (.voice, nil))
    #expect(launch(new) == (nil, nil) && launch(new, access: false) == (nil, .permissions))

    // An older version with either provider and with unchanged settings
    for old in [TestDefaults(.kokoro), TestDefaults(.system), TestDefaults()] {
        old.set(true, forKey: "introduced")
        #expect(launch(old, access: false) == (nil, .permissions))
        #expect(launch(old) == (nil, .reading))
        #expect(launch(old) == (nil, nil))
    }
    // One that has the introduction too
    let unfinished = TestDefaults()
    unfinished.set(Onboarding.Step.access.rawValue, forKey: "onboarding")
    #expect(launch(unfinished) == (.access, nil))
    #expect(launch(unfinished) == (nil, nil))
}

@Test func aNewUserStartsWithMacVoicesAndAnEarlierChoiceStays() {
    let store = TestDefaults()
    #expect(Preferences.load(from: store).provider == .system)
    for (saved, provider) in [("kokoro", SpeechProvider.kokoro), ("system", .system), ("future", .system)] {
        store.set(Data(#"{"providerID":"\#(saved)","voices":{"kokoro":"35"},"speed":1.3}"#.utf8), forKey: "reading")
        let preferences = Preferences.load(from: store)
        #expect(preferences.provider == provider)
        #expect(preferences.voices == ["kokoro": "35"] && preferences.quality == .full && preferences.speed == 1.3)
    }
}

/// Older versions contained the data and saved Kokoro as the provider with the first changed setting.
@Test @MainActor func aMacVoiceReadsWhileKokoroIsMissing() async throws {
    _ = NSApplication.shared
    let helper = try FakeHelper("cat > /dev/null", installed: [])
    defer { helper.remove() }
    let store = TestDefaults(), engine = SpeechEngine(files: helper.files), voice = SilentSynthesizer()
    engine.synthesizer = voice
    store.set(Data(#"{"providerID":"kokoro","voices":{"kokoro":"35"},"quality":"full"}"#.utf8), forKey: "reading")
    let reader = Reader(store: store, checkAccess: { _ in true }, speech: engine)
    defer { reader.stop() }
    reader.refreshVoices()
    let mac = reader.voice
    // The saved voice is Sara, who speaks Italian.
    #expect(reader.voices.first { $0.id == mac }?.language == "it-IT")
    func read(_ text: String) async throws {
        reader.lookup(for: .shortcut) { .found(Passage(text: text)) }
        try #require(try await eventually { reader.canPause })
    }

    #expect(reader.preferences.provider == .kokoro && reader.provider == .system)
    #expect(!reader.voices.contains { $0.id == "35" })
    try await read("One.")
    #expect(voice.queue.map(\.speechString) == ["One."])
    #expect(helper.launches.isEmpty)

    // The reading goes on with its voice. The next one uses Kokoro, with the voice from before.
    func install(fails: Bool = false) async {
        reader.kokoro.install { installer, _ in
            if fails { throw URLError(.notConnectedToInternet) }
            try helper.install(installer.quality)
        }
        #expect(reader.installations.count == 1)
        await reader.kokoro.installation?.value
        #expect(reader.installations.isEmpty)
    }
    func hasFailed() -> Bool { if case .failed = reader.kokoro.state { true } else { false } }
    await install(fails: true)
    #expect(hasFailed() && reader.provider == .system)
    await install()
    #expect(!hasFailed() && reader.canPause)
    #expect(reader.provider == .kokoro && reader.voice == "35")
    reader.stop()
    try await read("Two.")
    #expect(try await eventually { helper.launches == [""] })
    #expect(voice.queue.count == 1)

    // Each quality has its own data.
    reader.preferences.quality = .compact
    #expect(reader.provider == .system && reader.voice == mac)
    reader.preferences.quality = .full
    #expect(reader.provider == .kokoro && reader.voice == "35")
    try await read("Three.")
    #expect(try await eventually { helper.launches.count == 2 })
    reader.removeKokoro()
    #expect(reader.active == nil && reader.provider == .system && reader.voice == mac)
    #expect(try await eventually { !helper.isRunning })
    #expect(!reader.kokoro.isInstalled)
    #expect(Preferences.load(from: store).voices == ["kokoro": "35"] && Preferences.load(from: store).provider == .kokoro)

    // The sample follows the language of the voice, so it can't go on.
    reader.preview()
    #expect(voice.queue.count == 2 && reader.active == .preview)
    await install()
    #expect(reader.active == nil && reader.provider == .kokoro)
    // It can if the other quality or Mac voices are chosen.
    reader.preferences.quality = .compact
    let other = reader.kokoro
    other.install { installer, _ in try helper.install(installer.quality) }
    reader.preferences.quality = .full
    reader.preview()
    await other.installation?.value
    #expect(other.isInstalled && reader.active == .preview)
    reader.removeKokoro()
    reader.preferences.provider = .system
    reader.preview()
    await install()
    #expect(reader.active == .preview)

    // Someone deletes the files.
    reader.preferences.provider = .kokoro
    await install()
    #expect(reader.voice == "35")
    try FileManager.default.removeItem(at: helper.files.data)
    try await read("Four.")
    #expect(reader.provider == .system && reader.voice == mac && voice.queue.last?.voice?.identifier == mac)
    // They come back.
    try helper.install(.full)
    reader.stop()
    try await read("Five.")
    #expect(reader.voice == "35")
    let app = AppDelegate(reader: reader)
    app.navigation.page = .reading
    for isMissing in [true, false] {
        if isMissing { try FileManager.default.removeItem(at: helper.files.data) } else { try helper.install(.full) }
        app.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification))
        #expect(reader.voice == (isMissing ? mac : "35"))
    }

    // A Mac voice that was picked wins over the language.
    reader.removeKokoro()
    let picked = try #require(reader.voices.first { $0.language == "en-US" }).id
    reader.voice = picked
    reader.preferences.provider = .kokoro
    #expect(reader.provider == .system && reader.voice == picked)
}

@Test(arguments: [(["it-IT", "en-US"], "Sara"), (["fr-CA"], "Siwis"), (["es-MX"], "Dora"), (["pt-PT"], "Dora"), (["hi-IN"], "Alpha"),
                  (["zh-Hant-TW"], "Xiaobei"), (["en-US", "it-IT"], "Heart"), (["en-GB"], "Heart"), (["de-DE"], "Heart"),
                  (["de-DE", "en-GB", "fr-FR"], "Heart"), (["ca-ES", "es-ES"], "Dora"), (["fil-PH"], "Heart"), ([], "Heart")])
func kokoroStartsWithAPreferredLanguage(languages: [String], expected: String) {
    let voices = SpeechVoice.kokoro(for: languages)
    #expect(voices.first?.name == expected)
    #expect(voices.count == SpeechVoice.kokoro.count && Set(voices) == Set(SpeechVoice.kokoro))
}

/// Versions that contained Kokoro stored `true` after the first launch and read with Heart, who speaks American English.
@Test(arguments: [(SpeechProvider.kokoro, false, "35" as String?, "it-IT"), (.kokoro, true, "3", "en-US"), (.system, true, nil, "it-IT")])
@MainActor func theFirstVoiceFollowsTheMacUnlessKokoroReadBefore(provider: SpeechProvider, isUpdate: Bool, kokoro: String?, language: String) throws {
    let helper = try FakeHelper(""), defaults = UserDefaults.standard, domain = UserDefaults.argumentDomain
    let arguments = defaults.volatileDomain(forName: domain)
    defaults.setVolatileDomain(["AppleLanguages": ["it-IT"]], forName: domain)
    defer {
        defaults.setVolatileDomain(arguments, forName: domain)
        helper.remove()
    }
    let store = TestDefaults(provider)
    if isUpdate { store.set(true, forKey: "introduced") }
    // The second launch is no update any more.
    for _ in 1...2 {
        let reader = Reader(store: store, speech: SpeechEngine(files: helper.files))
        reader.refreshVoices()
        #expect(reader.voices.first?.language == (kokoro == nil ? "it-IT" : "it"))
        if let kokoro { #expect(reader.voice == kokoro) }
        // Until Kokoro is downloaded, a Mac voice reads in the same language.
        try FileManager.default.removeItem(at: helper.files.data)
        reader.refreshVoices()
        #expect(reader.voices.first?.language == language)
        #expect(reader.preferences.voices["kokoro"] == (isUpdate ? kokoro : nil))
        try helper.install(.full)
        store.set(2, forKey: "introduced")
    }
}

/// An update can lose its access, and then it still looks new at the next launch.
@Test @MainActor func aFirstVoiceChosenAfterTheUpdateStays() throws {
    _ = NSApplication.shared
    let helper = try FakeHelper(""), store = TestDefaults(.system)
    defer { helper.remove() }
    store.set(true, forKey: "introduced")
    for _ in 1...2 {
        let reader = Reader(store: store, checkAccess: { _ in false }, speech: SpeechEngine(files: helper.files))
        reader.preferences.provider = .kokoro
        #expect(reader.preferences.voices.isEmpty)
    }
}

private let italian = "Il pappagallo dorme sul ramo più alto. Quando si sveglia, vola sopra il giardino e chiama gli altri."

@Test(arguments: [
    ("en-US", italian, "it"), ("en-US", "Der Papagei sitzt auf dem Ast und schaut in den Garten.", "de"),
    ("it-IT", "We walked along the river until it got dark, and then we took the last bus home.", "en"),
    ("en-US", "今天天气很好，我们一起去公园散步吧。", "zh-Hans"), ("en-US", "東京へ行きます。明日は雨が降るでしょう。", "ja"),
    ("en-US", "बिल्ली सोफ़े पर सो रही है और बाहर बारिश हो रही है।", "hi"),
    // Another region or script
    ("it-IT", italian, nil), ("en-GB", "The parrot sleeps on the highest branch and dreams of a color.", nil),
    ("pt-PT", "O papagaio dorme no galho mais alto e sonha com o ônibus para o trem.", nil),
    ("zh-CN", "臺灣位於東亞、太平洋西北側的島嶼，四面環海。", nil), ("yue-HK", "香港是中華人民共和國的特別行政區，位於南海沿岸。", nil),
    // Too short, mostly numbers, or code
    ("en-US", "Apri il menu", nil), ("en-US", "Ciao!", nil), ("en-US", "€ 1.250,00 + € 300,00 (22 %) 10/12/2026", nil),
    ("it-IT", "func preview() { if active != nil { stop(); return }; let passage = sampleView?.passage(at: nil) }", nil),
    // Two languages, a foreign title and names
    ("en-US", "The meeting is tomorrow at nine. La riunione è domani alle nove.", nil),
    ("en-US", "“La vita è bella” is a film by Roberto Benigni. It won three awards and is still shown in many schools.", nil),
    ("en-US", "Guests: Giulia Rossi, Marco Bianchi, Chiara Esposito, Lorenzo Ricci", nil),
    ("it-IT", "Via Cavour 34, 00184 Roma, Italia\nVia Verdi 65, 20121 Milano, Italia", nil),
    ("en-US", "Agnieszka Wiśniewska, Krzysztof Kowalczyk, Małgorzata Wójcik, Stanisław Lewandowski", nil),
    // macOS takes these for Portuguese, Catalan and Indonesian, and the Russian ones for Kazakh.
    ("es-ES", "A Eirexe é un lugar da parroquia de Rubián de Cima, no concello lugués do Incio, na comarca de Sarria.", nil),
    ("fr-FR", "Los Olmos es un municipi de la província espanhòla de Teròl dins la Comunautat Autonòma d'Aragon e las Corts.", nil),
    ("en-US", "Ang Maynila ang kabisera ng Pilipinas at isa sa mga pinakamataong lungsod sa buong mundo.", nil),
    ("ru-RU", "Санту-Антониу-ду-Левержер (порт. Santo Antônio do Leverger) — муниципалитет в Бразилии, входит в штат Мату-Гросу.", nil),
    ("en-US", "Санту-Антониу-ду-Левержер (порт. Santo Antônio do Leverger) — муниципалитет в Бразилии, входит в штат Мату-Гросу.", "ru"),
    ("es-ES", "O papagaio dorme no galho mais alto e sonha com uma viagem de avião para as montanhas.", "pt"),
    ("en-US", "El lloro dorm a la branca més alta i somia amb un viatge en vaixell fins a les illes.", "ca"),
    ("en-US", "Hem de comprar-lo abans que tanquin les botigues i enviar-lo demà al matí a casa dels avis.", "ca"),
    ("en-US", "Burung beo itu tidur di dahan yang paling tinggi dan bermimpi tentang laut.", "id"),
    ("ru-RU", "Тоты құс ең биік бұтақта ұйықтап жатыр және теңіз туралы түс көріп жатыр.", "kk"),
    ("kk-KZ", "ҚАЗАҚСТАН РЕСПУБЛИКАСЫНЫҢ ЕҢБЕК КОДЕКСІ", nil),
    // macOS would take this for Croatian.
    ("sl-SI", "Slovenija je država v srednji Evropi, ki meji na Italijo, Avstrijo, Madžarsko in Hrvaško.", nil),
] as [(String, String, String?)])
func onlyAClearlyOtherLanguageCounts(voice: String, text: String, expected: String?) {
    #expect(SpeechLanguage.other(than: voice, in: text) == expected)
}

@Test(arguments: [
    ("en-US", "こんにちは", "ja"), ("it-IT", "カメラ", "ja"), ("zh-CN", "食べる。", "ja"), ("en-US", "안녕", "ko"), ("ja-JP", "3시 30분", "ko"),
    ("en-US", "สวัสดี", "th"), ("ar-001", "שלום", "he"), ("en-US", "Γιώργος Παππάς", "el"), ("hi-IN", "வணக்கம்", "ta"),
    // The voice reads it, or macOS doesn't know what the voice reads.
    ("ja-JP", "こんにちは", nil), ("ko-KR", "안녕하세요", nil), ("sl-SI", "こんにちは", nil),
    // Languages share these letters.
    ("en-US", "你好", nil), ("en-US", "東京", nil), ("uk-UA", "привет", nil), ("en-US", "سلام", nil), ("en-US", "नमस्ते", nil), ("en-US", "Ciao", nil),
    // One letter, two scripts and a formula
    ("en-US", "の", nil), ("en-US", "私は", nil), ("en-US", "Tシャツ", nil), ("en-US", "あ한", nil), ("en-US", "ソニーα", nil),
    ("en-US", "학교 學校", nil), ("en-US", "안녕하세요. こんにちは。", nil), ("en-US", "2αβ", nil), ("en-US", "α + β = γ", nil), ("en-US", "10 + 20", nil),
] as [(String, String, String?)])
func aSelectedWordCountsIfOnlyOneLanguageHasItsScript(voice: String, text: String, expected: String?) {
    #expect(SpeechLanguage.other(than: voice, in: text, isSelection: true) == expected)
    #expect(SpeechLanguage.other(than: voice, in: text) == nil)
}

@Test @MainActor func eachReadingHasAMacVoiceForItsLanguage() async throws {
    _ = NSApplication.shared
    let engine = silentEngine(), synthesizer = engine.synthesizer as! SilentSynthesizer, store = TestDefaults(.system)
    let reader = Reader(store: store, checkAccess: { _ in true }, speech: engine)
    defer { reader.stop() }
    reader.refreshVoices()
    func voices(_ language: String) -> [SpeechVoice] { reader.voices.filter { $0.language == language && !$0.isNovelty } }
    func read(_ text: String, isSelection: Bool = false) async throws -> AVSpeechSynthesisVoice? {
        reader.stop()
        reader.lookup(for: .shortcut) { .found(Passage(text: text, isSelection: isSelection)) }
        try #require(try await eventually { reader.canPause })
        return synthesizer.queue.last?.voice
    }
    let english = try #require(voices("en-GB").first).id
    reader.voice = english
    let saved = reader.preferences
    #expect(try await read("The parrot sleeps on the highest branch of the tree.")?.identifier == english)
    #expect(try await read("こんにちは")?.identifier == english)
    #expect(try await read("こんにちは", isSelection: true)?.language == "ja-JP")
    #expect(try await read(italian)?.language == "it-IT")
    // It stays for the whole reading, and only for that one.
    reader.togglePause()
    reader.press(.next)
    reader.press(.faster)
    reader.togglePause()
    #expect(try await eventually { synthesizer.queue.last?.speechString.hasPrefix("Quando") == true })
    #expect(synthesizer.queue.last?.voice?.language == "it-IT")
    #expect(reader.preferences == saved && reader.voice == english)
    // Without a voice for the language, the chosen one reads.
    let german = "Der Papagei sitzt auf dem Ast und schaut in den Garten."
    #expect(try await read(german)?.language == "de-DE")
    reader.refreshVoices(reader.voices.filter { $0.language != "de-DE" })
    #expect(try await read(german)?.identifier == english)
    reader.refreshVoices()
    // The sample and the picker keep theirs.
    #expect(try await read(italian)?.language == "it-IT")
    reader.stop()
    let count = synthesizer.queue.count
    reader.preview()
    #expect(synthesizer.queue.count > count && synthesizer.queue.last?.voice?.identifier == english)
    let french = try #require(voices("fr-CA").first)
    reader.preview(french)
    #expect(synthesizer.queue.last?.voice?.identifier == french.id)
    // A voice picked during a reading in another language stays for that language, and the one before for its own.
    let perroquet = "Le perroquet dort sur la plus haute branche et rêve de la mer."
    #expect(try await read(perroquet)?.language.hasPrefix("fr-") == true)
    reader.voice = french.id
    #expect(!reader.canPause)
    #expect(try await read(perroquet)?.identifier == french.id)
    #expect(try await read("The parrot sleeps on the highest branch of the tree.")?.identifier == english)
    reader.voice = english
    #expect(try await read(perroquet)?.identifier == french.id)
    #expect(Preferences.load(from: store).voices["system"] == english)
    // Without the voice chosen last for English, the one before it doesn't come back.
    let bells = try #require(reader.voices.first { $0.isNovelty && $0.language == "en-US" }).id, installed = reader.voices
    reader.voice = bells
    reader.voice = english
    reader.refreshVoices(installed.filter { $0.language != "en-GB" })
    reader.voice = french.id
    let other = try await read("The parrot sleeps on the highest branch of the tree.")
    #expect(other?.language.hasPrefix("en-") == true && other?.identifier != bells)
    reader.refreshVoices(installed)
    #expect(try await read("The parrot sleeps on the highest branch of the tree.")?.identifier == english)
    // Older settings have no voice for each language.
    reader.preferences.voices = ["system": english]
    reader.voice = french.id
    #expect(try await read("The parrot sleeps on the highest branch of the tree.")?.identifier == english)
}

@Test @MainActor func kokoroReadsTheLanguagesItSpeaksAndLeavesOthersToAMacVoice() async throws {
    _ = NSApplication.shared
    let helper = try FakeHelper(#"while read request; do echo "$request" >> asked; done"#)
    let engine = SpeechEngine(files: helper.files), synthesizer = SilentSynthesizer()
    engine.synthesizer = synthesizer
    let reader = Reader(store: TestDefaults(.kokoro), checkAccess: { _ in true }, speech: engine)
    defer {
        reader.stop()
        helper.remove()
    }
    reader.refreshVoices()
    reader.voice = "2"
    /// The Kokoro voice and its phonemizer
    func read(_ text: String) async throws -> [Substring] {
        reader.stop()
        try? FileManager.default.removeItem(at: helper.file("asked"))
        reader.lookup(for: .shortcut) { .found(Passage(text: text)) }
        func asked() -> [Substring] { ((try? String(contentsOf: helper.file("asked"), encoding: .utf8)) ?? "").split(separator: " ") }
        try #require(try await eventually { asked().count > 3 })
        return [asked()[0], asked()[2]]
    }
    #expect(try await read(italian) == ["35", "it"])
    #expect(try await read("The parrot sleeps on the highest branch of the tree.") == ["2", "en-us"])
    #expect(try await read("今天天气很好，我们一起去公园散步吧。") == ["45", "en-us"])
    // Nicola was chosen last.
    reader.voice = "36"
    #expect(try await read("The parrot sleeps on the highest branch of the tree.") == ["2", "en-us"])
    reader.voice = "2"
    #expect(try await read(italian) == ["36", "it"])
    #expect(synthesizer.queue.isEmpty)
    reader.stop()
    reader.lookup(for: .shortcut) { .found(Passage(text: "Der Papagei sitzt auf dem Ast und schaut in den Garten.")) }
    #expect(try await eventually { synthesizer.queue.last?.voice?.language == "de-DE" })
    #expect(reader.provider == .kokoro && reader.voice == "2")
}
