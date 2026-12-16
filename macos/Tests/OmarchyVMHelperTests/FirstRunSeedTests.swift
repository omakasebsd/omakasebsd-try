import Foundation
import Testing
@testable import OmarchyVMHelper

@Suite("First-run answers")
struct FirstRunSeedTests {
    private func answers() -> FirstRunAnswers {
        FirstRunAnswers(userName: "juraj", fullName: "Juraj Example", password: "kůň = horse",
                        hostName: "omakase.local", keyboard: KeyboardChoice(layout: "sk", variant: "qwerty"),
                        timeZone: "Europe/Bratislava")
    }

    @Test("The seed is the magic line, key=value lines, END and zeros to 64 KiB")
    func seedFormat() throws {
        let seed = answers().seed()
        #expect(seed.count == 64 * 1024)
        let text = try #require(String(data: seed.prefix { $0 != 0 }, encoding: .utf8))
        #expect(text == """
            OMAKASEBSD-SEED 1
            user=juraj
            name=Juraj Example
            password=kůň = horse
            hostname=omakase.local
            layout=sk
            variant=qwerty
            timezone=Europe/Bratislava
            END

            """)
        #expect(seed.suffix(from: text.utf8.count).allSatisfy { $0 == 0 })
    }

    @Test("Valid answers pass; each kind of bad answer names its problem")
    func validation() throws {
        try answers().validate(confirmation: "kůň = horse")
        func problem(_ change: (inout FirstRunAnswers) -> Void, confirmation: String? = nil) -> FirstRunAnswers.Problem? {
            var draft = answers()
            change(&draft)
            do {
                try draft.validate(confirmation: confirmation ?? draft.password)
                return nil
            } catch { return error as? FirstRunAnswers.Problem }
        }
        #expect(problem { $0.userName = "Juraj" } == .userName)
        #expect(problem { $0.userName = "1abc" } == .userName)
        #expect(problem { $0.userName = String(repeating: "a", count: 32) } == .userName)
        #expect(problem { $0.userName = "root" } == .userNameReserved)
        #expect(problem { $0.userName = "omakase" } == .userNameReserved)
        #expect(problem { $0.fullName = "a:b" } == .fullName)
        #expect(problem { $0.fullName = "a\nb" } == .fullName)
        #expect(problem { $0.password = "" } == .password)
        #expect(problem { $0.password = "two\nlines" } == .password)
        #expect(problem({ _ in }, confirmation: "other") == .passwordMismatch)
        #expect(problem { $0.hostName = "-bad" } == .hostName)
        #expect(problem { $0.hostName = "under_score" } == .hostName)
        #expect(problem { $0.keyboard = KeyboardChoice(layout: "xx") } == .keyboard)
        #expect(problem { $0.keyboard = KeyboardChoice(layout: "us", variant: "a b") } == .keyboard)
        #expect(problem { $0.timeZone = "Mars/Olympus" } == .timeZone)
    }

    @Test("Defaults come from the Mac where the guest can take them")
    func defaults() {
        let mac = FirstRunAnswers.defaults(timeZone: TimeZone(identifier: "Europe/Bratislava")!,
                                           macUserName: "juraj", macFullName: "Juraj Example",
                                           keyboard: KeyboardChoice(layout: "us"))
        #expect(mac.userName == "juraj")
        #expect(mac.fullName == "Juraj Example")
        #expect(mac.password.isEmpty)
        #expect(mac.hostName == "omakasebsd")
        #expect(mac.timeZone == "Europe/Bratislava")
        #expect(FirstRunAnswers.suggestedUserName(from: "John.Smith") == "")
        #expect(FirstRunAnswers.suggestedUserName(from: "Root") == "")
    }

    @Test("Mac input sources map to XKB layouts, unknown ones to US English")
    func keyboards() {
        #expect(KeyboardChoice.choice(forInputSource: "com.apple.keylayout.Slovak-QWERTY")
            == KeyboardChoice(layout: "sk", variant: "qwerty"))
        #expect(KeyboardChoice.choice(forInputSource: "com.apple.keylayout.German") == KeyboardChoice(layout: "de"))
        #expect(KeyboardChoice.choice(forInputSource: "com.apple.keylayout.Dvorak")
            == KeyboardChoice(layout: "us", variant: "dvorak"))
        #expect(KeyboardChoice.choice(forInputSource: "com.apple.inputmethod.Kotoeri") == KeyboardChoice(layout: "us"))
        #expect(KeyboardChoice.macLayouts.values.allSatisfy { $0.isValid })
        // Czech and Slovak start as QWERTY; their QWERTZ layouts stay in the list.
        #expect(KeyboardChoice.choice(forInputSource: "com.apple.keylayout.Slovak")
            == KeyboardChoice(layout: "sk", variant: "qwerty"))
        #expect(KeyboardChoice.choice(forInputSource: "com.apple.keylayout.Czech")
            == KeyboardChoice(layout: "cz", variant: "qwerty"))
        #expect(KeyboardChoice(layout: "sk").isValid)
        // The form offers the guest's layouts and variants, not layouts alone.
        #expect(KeyboardLayout.all.count > 400)
        #expect(Set(KeyboardLayout.all.map(\.choice)).count == KeyboardLayout.all.count)
        #expect(!KeyboardChoice(layout: "sk", variant: "nonesuch").isValid)
        #expect(KeyboardChoice(layout: "sk", variant: "qwerty").title == "Slovak (qwerty)")
        #expect(KeyboardChoice(layout: "sk").title == "Slovak")
    }

    @Test("The seed file is private, and removing it leaves nothing")
    func writesPrivately() throws {
        let parent = FileManager.default.temporaryDirectory
            .appendingPathComponent("first-run-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: parent) }

        let seed = try FirstRunSeed.write(answers(), under: parent)
        let directory = try FileManager.default.attributesOfItem(atPath: seed.directory.path)
        let file = try FileManager.default.attributesOfItem(atPath: seed.file.path)
        #expect((directory[.posixPermissions] as? NSNumber)?.intValue == 0o700)
        #expect((file[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        #expect(try Data(contentsOf: seed.file) == answers().seed())

        seed.remove()
        #expect(try FileManager.default.contentsOfDirectory(atPath: parent.path).isEmpty)
    }

    @Test("Test answers come from the named file, which is then deleted, and only when it is named")
    func testAnswers() throws {
        #expect(try FirstRunAnswers.takeTestAnswers(environment: [:]) == nil)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("answers.json")
        let json = #"{"user":"juraj","name":"Juraj Example","password":"kůň = horse","hostname":"omakase.local","layout":"sk","variant":"qwerty","timezone":"Europe/Bratislava"}"#
        try Data(json.utf8).write(to: file)
        let key = FirstRunAnswers.testAnswersEnvironmentKey
        #expect(try FirstRunAnswers.takeTestAnswers(environment: [key: file.path]) == answers())
        #expect(!FileManager.default.fileExists(atPath: file.path))

        try Data(#"{"user":"root","password":"x","hostname":"h","layout":"us","timezone":"UTC"}"#.utf8).write(to: file)
        #expect(throws: FirstRunAnswers.Problem.userNameReserved) {
            try FirstRunAnswers.takeTestAnswers(environment: [key: file.path])
        }
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test("UTC, the fallback for a time zone macOS does not know, is offered and accepted")
    func utcFallback() throws {
        var utc = answers()
        utc.timeZone = "UTC"
        #expect(FirstRunAnswers.timeZones.contains("UTC"))
        try utc.validate(confirmation: utc.password)
        let unknown = FirstRunAnswers.defaults(timeZone: TimeZone(secondsFromGMT: 3600)!, macUserName: "juraj",
                                               macFullName: "", keyboard: KeyboardChoice(layout: "us"))
        #expect(FirstRunAnswers.timeZones.contains(unknown.timeZone))
    }
}
