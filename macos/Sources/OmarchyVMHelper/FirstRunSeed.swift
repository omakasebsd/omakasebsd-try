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
                         keyboard: KeyboardChoice = .standard) -> FirstRunAnswers {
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

    /// One of the guest's layouts and variants (XKBLayouts.swift).
    var isValid: Bool {
        KeyboardLayout.all.contains { $0.code == layout && $0.variant == variant }
    }

    var title: String {
        KeyboardLayout.all.first { $0.code == layout && $0.variant == variant }?.name
            ?? (variant.isEmpty ? layout : "\(layout) (\(variant))")
    }

    /// What the form offers first: US English, whatever the Mac uses.
    static let standard = KeyboardChoice(layout: "us")
}

struct KeyboardLayout: Equatable {
    let code: String
    let variant: String
    let name: String

    var choice: KeyboardChoice { KeyboardChoice(layout: code, variant: variant) }
}
