import Carbon.HIToolbox
import Darwin
import Foundation

/// The answers of the first-run form, which the guest applies on the first
/// boot of a new VM (try/firstboot in the OmakaseBSD repository): the user
/// in place of omakase, the password, the host name, the keyboard and the
/// time zone. They reach the guest on a small raw disk, the seed, which
/// the launcher attaches only to a VM it creates (run-qemu-gpu.sh) and the
/// guest overwrites with zeros once read. The password is written nowhere
/// else: not to the settings, not to the logs, not to the app's folders.
struct FirstRunAnswers: Equatable {
    var userName: String
    var fullName: String
    var password: String
    var hostName: String
    var keyboard: KeyboardChoice
    var timeZone: String

    enum Problem: Error, Equatable, LocalizedError {
        case userName, userNameReserved, fullName, password, passwordMismatch, hostName, keyboard, timeZone

        var errorDescription: String? {
            switch self {
            case .userName:
                "The user name starts with a lowercase letter and has up to 31 lowercase letters, digits and hyphens."
            case .userNameReserved: "That user name belongs to the system. Choose another."
            case .fullName: "The full name cannot contain a colon or a line break."
            case .password: "Choose a password. It cannot contain a line break."
            case .passwordMismatch: "The passwords do not match."
            case .hostName: "The host name has letters, digits and hyphens, in parts separated by dots."
            case .keyboard: "Choose a keyboard layout."
            case .timeZone: "Choose a time zone."
            }
        }
    }

    /// OpenBSD's own accounts and groups, which the guest would refuse too.
    static let reservedUserNames: Set<String> = [
        "root", "daemon", "operator", "bin", "build", "sshd", "www", "nobody", "uucp", "games",
        "toor", "sync", "smmsp", "popa3d", "named", "proxy", "wheel", "staff", "kmem", "sys",
        "tty", "dialer", "network", "auth", "guest", "utmp", "crontab", "authpf", "wsrc", "users",
        "omakase",
    ]

    /// The time zones offered: macOS's known zones and UTC, which macOS
    /// does not list under that name but OpenBSD has.
    static let timeZones: [String] = (TimeZone.knownTimeZoneIdentifiers + ["UTC"]).sorted()

    static func defaults(timeZone: TimeZone = .current, macUserName: String = NSUserName(),
                         macFullName: String = NSFullUserName(),
                         keyboard: KeyboardChoice = KeyboardChoice.fromMac()) -> FirstRunAnswers {
        FirstRunAnswers(
            userName: suggestedUserName(from: macUserName),
            fullName: macFullName.contains(":") ? "" : macFullName,
            password: "",
            hostName: "omakasebsd",
            keyboard: keyboard,
            timeZone: timeZones.contains(timeZone.identifier) ? timeZone.identifier : "UTC"
        )
    }

    /// For tests of a built app only: `OMAKASEBSD_TEST_FIRST_RUN_ANSWERS`
    /// names a JSON file whose answers stand in for the form, and the app
    /// launches at once. The file is deleted as soon as it has been read, as
    /// it holds a password. Without the variable nothing here runs.
    static let testAnswersEnvironmentKey = "OMAKASEBSD_TEST_FIRST_RUN_ANSWERS"

    static func takeTestAnswers(environment: [String: String] = ProcessInfo.processInfo.environment) throws
        -> FirstRunAnswers? {
        guard let path = environment[testAnswersEnvironmentKey], !path.isEmpty else { return nil }
        let url = URL(fileURLWithPath: path)
        defer { try? FileManager.default.removeItem(at: url) }
        let data = try Data(contentsOf: url)
        guard data.count <= 65_536 else { throw Problem.password }
        let payload = try JSONDecoder().decode(TestPayload.self, from: data)
        let answers = FirstRunAnswers(
            userName: payload.user, fullName: payload.name ?? "", password: payload.password,
            hostName: payload.hostname,
            keyboard: KeyboardChoice(layout: payload.layout, variant: payload.variant ?? ""),
            timeZone: payload.timezone
        )
        try answers.validate(confirmation: payload.password)
        return answers
    }

    private struct TestPayload: Decodable {
        let user: String
        let name: String?
        let password: String
        let hostname: String
        let layout: String
        let variant: String?
        let timezone: String
    }

    /// The Mac's short name if the guest can take it, else nothing.
    static func suggestedUserName(from macUserName: String) -> String {
        let name = macUserName.lowercased()
        return (try? validUserName(name)) != nil ? name : ""
    }

    private static func validUserName(_ name: String) throws {
        guard name.range(of: "^[a-z][a-z0-9-]{0,30}$", options: .regularExpression) != nil else {
            throw Problem.userName
        }
        guard !reservedUserNames.contains(name) else { throw Problem.userNameReserved }
    }

    func validate(confirmation: String) throws {
        try Self.validUserName(userName)
        guard !fullName.contains(where: { $0 == ":" || $0.isNewline || $0 == "\0" }), fullName.utf8.count <= 200 else {
            throw Problem.fullName
        }
        guard !password.isEmpty, !password.contains(where: { $0.isNewline || $0 == "\0" }),
              password.utf8.count <= 1024 else { throw Problem.password }
        guard password == confirmation else { throw Problem.passwordMismatch }
        let label = "[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?"
        guard hostName.count <= 253,
              hostName.range(of: "^\(label)(\\.\(label))*$", options: .regularExpression) != nil else {
            throw Problem.hostName
        }
        guard keyboard.isValid else { throw Problem.keyboard }
        guard Self.timeZones.contains(timeZone), !timeZone.contains("..") else {
            throw Problem.timeZone
        }
    }

    /// The seed disk: the magic line, "key=value" lines, "END", then zeros
    /// to 64 KiB. Validated answers have no line breaks in their values.
    func seed() -> Data {
        var lines = ["OMAKASEBSD-SEED 1"]
        lines.append("user=\(userName)")
        if !fullName.isEmpty { lines.append("name=\(fullName)") }
        lines.append("password=\(password)")
        lines.append("hostname=\(hostName)")
        lines.append("layout=\(keyboard.layout)")
        if !keyboard.variant.isEmpty { lines.append("variant=\(keyboard.variant)") }
        lines.append("timezone=\(timeZone)")
        lines.append("END")
        var data = Data((lines.joined(separator: "\n") + "\n").utf8)
        data.append(Data(count: max(0, FirstRunSeed.size - data.count)))
        return data
    }
}

/// The seed file handed to the launcher, which moves it into its run
/// directory and deletes it when QEMU stops; whatever is left is deleted
/// here when the VM exits.
struct FirstRunSeed {
    static let size = 64 * 1024
    static let environmentKey = "OMAKASEBSD_VM_SEED"

    let directory: URL
    var file: URL { directory.appendingPathComponent("seed.img") }

    /// Writes the seed into a new folder only this user can open, in the
    /// user's own temporary folder, with O_EXCL so nothing is followed.
    static func write(_ answers: FirstRunAnswers,
                      under parent: URL = FileManager.default.temporaryDirectory) throws -> FirstRunSeed {
        let directory = parent.appendingPathComponent("omakasebsd-seed-\(UUID().uuidString)", isDirectory: true)
        guard mkdir(directory.path, 0o700) == 0 else {
            throw HelperError.io("Could not prepare the first-run answers (\(String(cString: strerror(errno)))).")
        }
        let seed = FirstRunSeed(directory: directory)
        var data = answers.seed()
        defer { data.resetBytes(in: 0..<data.count) }
        let fd = open(seed.file.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else {
            seed.remove()
            throw HelperError.io("Could not prepare the first-run answers (\(String(cString: strerror(errno)))).")
        }
        let written = data.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
        close(fd)
        guard written == data.count else {
            seed.remove()
            throw HelperError.io("Could not write the first-run answers.")
        }
        return seed
    }

    func remove() {
        unlink(file.path)
        rmdir(directory.path)
    }
}

/// An XKB layout and variant for the guest's desktop (start-omarchy reads
/// them from ~/.config/omarchy/keyboard-layouts).
struct KeyboardChoice: Equatable, Hashable {
    var layout: String
    var variant: String = ""

    var isValid: Bool {
        KeyboardLayout.all.contains { $0.code == layout } &&
            (variant.isEmpty || variant.range(of: "^[A-Za-z0-9_-]{1,40}$", options: .regularExpression) != nil)
    }

    var title: String {
        let name = KeyboardLayout.all.first { $0.code == layout }?.name ?? layout
        return variant.isEmpty ? name : "\(name), \(Self.variantNames[variant] ?? variant)"
    }

    static let variantNames = [
        "qwerty": "QWERTY", "dvorak": "Dvorak", "colemak": "Colemak", "intl": "international",
        "mac": "Macintosh", "nodeadkeys": "no dead keys",
    ]

    /// Mac keyboard layouts by input source ID ("com.apple.keylayout.X") and
    /// their XKB counterparts.
    static let macLayouts: [String: KeyboardChoice] = [
        "US": .init(layout: "us"), "ABC": .init(layout: "us"), "USExtended": .init(layout: "us"),
        "USInternational-PC": .init(layout: "us", variant: "intl"),
        "Dvorak": .init(layout: "us", variant: "dvorak"), "Colemak": .init(layout: "us", variant: "colemak"),
        "British": .init(layout: "gb"), "British-PC": .init(layout: "gb"), "Irish": .init(layout: "ie"),
        "Australian": .init(layout: "us"), "Canadian": .init(layout: "us"),
        "Canadian-CSA": .init(layout: "ca"), "CanadianFrench-PC": .init(layout: "ca"),
        "German": .init(layout: "de"), "Austrian": .init(layout: "at"),
        "SwissGerman": .init(layout: "ch"), "SwissFrench": .init(layout: "ch", variant: "fr"),
        "French": .init(layout: "fr"), "French-PC": .init(layout: "fr"), "French-numerical": .init(layout: "fr"),
        "Belgian": .init(layout: "be"), "Dutch": .init(layout: "nl"),
        "Spanish": .init(layout: "es"), "Spanish-ISO": .init(layout: "es"), "LatinAmerican": .init(layout: "latam"),
        "Italian": .init(layout: "it"), "Italian-Pro": .init(layout: "it"),
        "Portuguese": .init(layout: "pt"), "Brazilian": .init(layout: "br"), "Brazilian-Pro": .init(layout: "br"),
        "Czech": .init(layout: "cz"), "Czech-QWERTY": .init(layout: "cz", variant: "qwerty"),
        "Slovak": .init(layout: "sk"), "Slovak-QWERTY": .init(layout: "sk", variant: "qwerty"),
        "Polish": .init(layout: "pl"), "PolishPro": .init(layout: "pl"),
        "Hungarian": .init(layout: "hu"), "Hungarian-QWERTY": .init(layout: "hu", variant: "qwerty"),
        "Slovenian": .init(layout: "si"), "Croatian": .init(layout: "hr"), "Croatian-PC": .init(layout: "hr"),
        "Serbian-Latin": .init(layout: "rs", variant: "latin"), "Serbian": .init(layout: "rs"),
        "Romanian": .init(layout: "ro"), "Romanian-Standard": .init(layout: "ro"), "Bulgarian": .init(layout: "bg"),
        "Swedish": .init(layout: "se"), "Swedish-Pro": .init(layout: "se"),
        "Norwegian": .init(layout: "no"), "NorwegianExtended": .init(layout: "no"),
        "Danish": .init(layout: "dk"), "Finnish": .init(layout: "fi"), "FinnishExtended": .init(layout: "fi"),
        "Icelandic": .init(layout: "is"), "Estonian": .init(layout: "ee"),
        "Latvian": .init(layout: "lv"), "Lithuanian": .init(layout: "lt"),
        "Russian": .init(layout: "ru"), "RussianWin": .init(layout: "ru"), "Russian-Phonetic": .init(layout: "ru", variant: "phonetic"),
        "Ukrainian": .init(layout: "ua"), "Ukrainian-PC": .init(layout: "ua"), "Byelorussian": .init(layout: "by"),
        "Greek": .init(layout: "gr"), "Turkish": .init(layout: "tr"), "Turkish-QWERTY": .init(layout: "tr"),
        "Turkish-QWERTY-PC": .init(layout: "tr"), "Hebrew": .init(layout: "il"), "Arabic": .init(layout: "ara"),
        "Persian": .init(layout: "ir"), "Georgian-QWERTY": .init(layout: "ge"), "Armenian-HMQWERTY": .init(layout: "am"),
        "Kazakh": .init(layout: "kz"), "Thai": .init(layout: "th"), "Vietnamese": .init(layout: "vn"),
    ]

    /// The keyboard of the Mac's current input source, or US English.
    static func fromMac() -> KeyboardChoice {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let pointer = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else {
            return KeyboardChoice(layout: "us")
        }
        let identifier = Unmanaged<CFString>.fromOpaque(pointer).takeUnretainedValue() as String
        return choice(forInputSource: identifier)
    }

    static func choice(forInputSource identifier: String) -> KeyboardChoice {
        let prefix = "com.apple.keylayout."
        guard identifier.hasPrefix(prefix),
              let choice = macLayouts[String(identifier.dropFirst(prefix.count))], choice.isValid else {
            return KeyboardChoice(layout: "us")
        }
        return choice
    }
}

struct KeyboardLayout: Equatable {
    let code: String
    let name: String

    /// The layouts of OpenBSD 8.0's X.Org (xkb/rules/evdev.lst, "! layout").
    static let all: [KeyboardLayout] = [
        KeyboardLayout(code: "af", name: "Afghani"),
        KeyboardLayout(code: "al", name: "Albanian"),
        KeyboardLayout(code: "et", name: "Amharic"),
        KeyboardLayout(code: "ara", name: "Arabic"),
        KeyboardLayout(code: "ma", name: "Arabic (Morocco)"),
        KeyboardLayout(code: "sy", name: "Arabic (Syria)"),
        KeyboardLayout(code: "am", name: "Armenian"),
        KeyboardLayout(code: "az", name: "Azerbaijani"),
        KeyboardLayout(code: "ml", name: "Bambara"),
        KeyboardLayout(code: "by", name: "Belarusian"),
        KeyboardLayout(code: "be", name: "Belgian"),
        KeyboardLayout(code: "dz", name: "Berber (Algeria, Latin characters)"),
        KeyboardLayout(code: "ba", name: "Bosnian"),
        KeyboardLayout(code: "brai", name: "Braille"),
        KeyboardLayout(code: "bg", name: "Bulgarian"),
        KeyboardLayout(code: "mm", name: "Burmese"),
        KeyboardLayout(code: "cn", name: "Chinese"),
        KeyboardLayout(code: "hr", name: "Croatian"),
        KeyboardLayout(code: "cz", name: "Czech"),
        KeyboardLayout(code: "dk", name: "Danish"),
        KeyboardLayout(code: "mv", name: "Dhivehi"),
        KeyboardLayout(code: "nl", name: "Dutch"),
        KeyboardLayout(code: "bt", name: "Dzongkha"),
        KeyboardLayout(code: "au", name: "English (Australian)"),
        KeyboardLayout(code: "cm", name: "English (Cameroon)"),
        KeyboardLayout(code: "gh", name: "English (Ghana)"),
        KeyboardLayout(code: "ng", name: "English (Nigeria)"),
        KeyboardLayout(code: "za", name: "English (South Africa)"),
        KeyboardLayout(code: "gb", name: "English (UK)"),
        KeyboardLayout(code: "us", name: "English (US)"),
        KeyboardLayout(code: "epo", name: "Esperanto"),
        KeyboardLayout(code: "ee", name: "Estonian"),
        KeyboardLayout(code: "fo", name: "Faroese"),
        KeyboardLayout(code: "ph", name: "Filipino"),
        KeyboardLayout(code: "fi", name: "Finnish"),
        KeyboardLayout(code: "fr", name: "French"),
        KeyboardLayout(code: "ca", name: "French (Canada)"),
        KeyboardLayout(code: "cd", name: "French (Democratic Republic of the Congo)"),
        KeyboardLayout(code: "gn", name: "French (Guinea)"),
        KeyboardLayout(code: "tg", name: "French (Togo)"),
        KeyboardLayout(code: "ge", name: "Georgian"),
        KeyboardLayout(code: "de", name: "German"),
        KeyboardLayout(code: "at", name: "German (Austria)"),
        KeyboardLayout(code: "ch", name: "German (Switzerland)"),
        KeyboardLayout(code: "gr", name: "Greek"),
        KeyboardLayout(code: "il", name: "Hebrew"),
        KeyboardLayout(code: "hu", name: "Hungarian"),
        KeyboardLayout(code: "is", name: "Icelandic"),
        KeyboardLayout(code: "in", name: "Indian"),
        KeyboardLayout(code: "id", name: "Indonesian (Jawi)"),
        KeyboardLayout(code: "iq", name: "Iraqi"),
        KeyboardLayout(code: "ie", name: "Irish"),
        KeyboardLayout(code: "it", name: "Italian"),
        KeyboardLayout(code: "jp", name: "Japanese"),
        KeyboardLayout(code: "nec_vndr/jp", name: "Japanese (PC-98xx Series)"),
        KeyboardLayout(code: "kz", name: "Kazakh"),
        KeyboardLayout(code: "kh", name: "Khmer (Cambodia)"),
        KeyboardLayout(code: "kr", name: "Korean"),
        KeyboardLayout(code: "kg", name: "Kyrgyz"),
        KeyboardLayout(code: "la", name: "Lao"),
        KeyboardLayout(code: "lv", name: "Latvian"),
        KeyboardLayout(code: "lt", name: "Lithuanian"),
        KeyboardLayout(code: "mk", name: "Macedonian"),
        KeyboardLayout(code: "my", name: "Malay (Jawi)"),
        KeyboardLayout(code: "bn", name: "Malay (Jawi)"),
        KeyboardLayout(code: "mt", name: "Maltese"),
        KeyboardLayout(code: "mao", name: "Maori"),
        KeyboardLayout(code: "md", name: "Moldavian"),
        KeyboardLayout(code: "mn", name: "Mongolian"),
        KeyboardLayout(code: "me", name: "Montenegrin"),
        KeyboardLayout(code: "np", name: "Nepali"),
        KeyboardLayout(code: "no", name: "Norwegian"),
        KeyboardLayout(code: "ir", name: "Persian"),
        KeyboardLayout(code: "pl", name: "Polish"),
        KeyboardLayout(code: "pt", name: "Portuguese"),
        KeyboardLayout(code: "br", name: "Portuguese (Brazil)"),
        KeyboardLayout(code: "ro", name: "Romanian"),
        KeyboardLayout(code: "ru", name: "Russian"),
        KeyboardLayout(code: "rs", name: "Serbian"),
        KeyboardLayout(code: "lk", name: "Sinhala (phonetic)"),
        KeyboardLayout(code: "sk", name: "Slovak"),
        KeyboardLayout(code: "si", name: "Slovenian"),
        KeyboardLayout(code: "es", name: "Spanish"),
        KeyboardLayout(code: "latam", name: "Spanish (Latin American)"),
        KeyboardLayout(code: "ke", name: "Swahili (Kenya)"),
        KeyboardLayout(code: "tz", name: "Swahili (Tanzania)"),
        KeyboardLayout(code: "se", name: "Swedish"),
        KeyboardLayout(code: "tw", name: "Taiwanese"),
        KeyboardLayout(code: "tj", name: "Tajik"),
        KeyboardLayout(code: "th", name: "Thai"),
        KeyboardLayout(code: "bw", name: "Tswana"),
        KeyboardLayout(code: "tr", name: "Turkish"),
        KeyboardLayout(code: "tm", name: "Turkmen"),
        KeyboardLayout(code: "ua", name: "Ukrainian"),
        KeyboardLayout(code: "pk", name: "Urdu (Pakistan)"),
        KeyboardLayout(code: "uz", name: "Uzbek"),
        KeyboardLayout(code: "vn", name: "Vietnamese"),
        KeyboardLayout(code: "sn", name: "Wolof"),
    ]
}
