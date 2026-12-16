import AppKit

/// Asks for the user, password, host name, keyboard and time zone before a
/// new VM boots for the first time (FirstRunSeed.swift). Skip keeps the
/// image's defaults: the user omakase with the password omakase.
@MainActor
final class FirstRunForm: NSObject, NSWindowDelegate, NSTextFieldDelegate {
    enum Outcome {
        case answers(FirstRunAnswers)
        case skip
        case cancel
    }

    private let completion: (Outcome) -> Void
    private(set) var window: NSWindow!
    private let userField = NSTextField()
    private let fullNameField = NSTextField()
    private let passwordField = NSSecureTextField()
    private let confirmationField = NSSecureTextField()
    private let hostField = NSTextField()
    private let keyboardPopup = NSPopUpButton()
    private let timeZonePopup = NSPopUpButton()
    private let validationLabel = NSTextField(wrappingLabelWithString: "")
    private var continueButton: NSButton!
    private var didFinish = false

    init(defaults: FirstRunAnswers, completion: @escaping (Outcome) -> Void) {
        self.completion = completion
        super.init()
        buildWindow(defaults)
        updateValidation()
    }

    func beginSheet(for parent: NSWindow) {
        parent.beginSheet(window)
        window.makeFirstResponder(userField.stringValue.isEmpty ? userField : passwordField)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        finish(.cancel)
        return false
    }

    private func finish(_ outcome: Outcome) {
        guard !didFinish else { return }
        didFinish = true
        // The fields let go of the password before the sheet goes.
        passwordField.stringValue = ""
        confirmationField.stringValue = ""
        window.sheetParent?.endSheet(window)
        window.orderOut(nil)
        completion(outcome)
    }

    private func buildWindow(_ defaults: FirstRunAnswers) {
        let width: CGFloat = 560
        window = NativeSheetChrome.window(title: "Set up OmakaseBSD", width: width)
        window.delegate = self

        let heading = NativeSheetChrome.header(
            symbol: "person.crop.circle", color: .systemBlue, title: "Your user in OmakaseBSD",
            subtitle: "Used once, as this VM starts for the first time. The password goes to the VM only; this Mac does not keep it."
        )

        configure(userField, value: defaults.userName, identifier: "user", label: "User name")
        configure(fullNameField, value: defaults.fullName, identifier: "full-name", label: "Full name")
        configure(passwordField, value: "", identifier: "password", label: "Password")
        configure(confirmationField, value: "", identifier: "password-again", label: "Password again")
        configure(hostField, value: defaults.hostName, identifier: "host", label: "Host name")

        var keyboards = KeyboardLayout.all.map { KeyboardChoice(layout: $0.code) }
        if !keyboards.contains(defaults.keyboard) { keyboards.insert(defaults.keyboard, at: 0) }
        for choice in keyboards {
            keyboardPopup.addItem(withTitle: choice.title)
            keyboardPopup.lastItem?.representedObject = choice
        }
        keyboardPopup.selectItem(at: keyboards.firstIndex(of: defaults.keyboard) ?? 0)
        keyboardPopup.identifier = NSUserInterfaceItemIdentifier("first-run-keyboard")
        keyboardPopup.setAccessibilityLabel("Keyboard layout")

        for zone in TimeZone.knownTimeZoneIdentifiers.sorted() {
            timeZonePopup.addItem(withTitle: zone.replacingOccurrences(of: "_", with: " "))
            timeZonePopup.lastItem?.representedObject = zone
        }
        if let index = timeZonePopup.itemArray.firstIndex(where: { $0.representedObject as? String == defaults.timeZone }) {
            timeZonePopup.selectItem(at: index)
        }
        timeZonePopup.identifier = NSUserInterfaceItemIdentifier("first-run-time-zone")
        timeZonePopup.setAccessibilityLabel("Time zone")

        let fieldWidth: CGFloat = 220
        for control in [userField, fullNameField, passwordField, confirmationField, hostField] as [NSView] {
            control.widthAnchor.constraint(equalToConstant: fieldWidth).isActive = true
        }
        keyboardPopup.widthAnchor.constraint(equalToConstant: fieldWidth).isActive = true
        timeZonePopup.widthAnchor.constraint(equalToConstant: fieldWidth).isActive = true

        let account = NativeSheetChrome.group([
            NativeSheetChrome.row(title: "User name", detail: "Lowercase, for logging in", control: userField),
            NativeSheetChrome.row(title: "Full name", control: fullNameField),
            NativeSheetChrome.row(title: "Password", detail: "Unlocks the desktop and doas", control: passwordField),
            NativeSheetChrome.row(title: "Password again", control: confirmationField),
        ])
        let system = NativeSheetChrome.group([
            NativeSheetChrome.row(title: "Host name", control: hostField),
            NativeSheetChrome.row(title: "Keyboard", detail: "From this Mac; Setup > Keyboard changes it later", control: keyboardPopup),
            NativeSheetChrome.row(title: "Time zone", detail: "From this Mac", control: timeZonePopup),
        ])

        NativeSheetChrome.styleFootnote(validationLabel)
        validationLabel.identifier = NSUserInterfaceItemIdentifier("first-run-validation")
        validationLabel.setAccessibilityElement(true)
        let validation = NativeSheetChrome.inset(validationLabel)
        validation.heightAnchor.constraint(greaterThanOrEqualToConstant: 28).isActive = true

        let skip = button("Skip", action: #selector(skip), identifier: "skip")
        skip.toolTip = "Start with the user omakase and the password omakase."
        let cancel = button("Cancel", action: #selector(cancel), identifier: "cancel")
        cancel.keyEquivalent = "\u{1b}"
        continueButton = button("Continue", action: #selector(submit), identifier: "continue")
        continueButton.keyEquivalent = "\r"
        let actions = NativeSheetChrome.actions(leading: [skip], trailing: [cancel, continueButton])

        let stack = NSStackView(views: [heading, account, system,
                                        NativeSheetChrome.footnote("Skip starts with the user omakase and the password omakase."),
                                        validation, actions])
        stack.spacing = 8
        stack.setCustomSpacing(16, after: heading)
        stack.setCustomSpacing(12, after: account)
        stack.setCustomSpacing(12, after: validation)
        NativeSheetChrome.install(stack, in: window, width: width)
    }

    private func configure(_ field: NSTextField, value: String, identifier: String, label: String) {
        field.stringValue = value
        field.delegate = self
        field.identifier = NSUserInterfaceItemIdentifier("first-run-\(identifier)")
        field.setAccessibilityLabel(label)
        // Nothing typed here is remembered or completed by the system.
        field.isAutomaticTextCompletionEnabled = false
        field.contentType = field is NSSecureTextField ? .newPassword : nil
    }

    private func button(_ title: String, action: Selector, identifier: String) -> NSButton {
        let button = NativeSheetChrome.button(title, target: self, action: action)
        button.identifier = NSUserInterfaceItemIdentifier("first-run-\(identifier)")
        return button
    }

    private var draft: FirstRunAnswers {
        FirstRunAnswers(
            userName: userField.stringValue,
            fullName: fullNameField.stringValue,
            password: passwordField.stringValue,
            hostName: hostField.stringValue,
            keyboard: keyboardPopup.selectedItem?.representedObject as? KeyboardChoice ?? KeyboardChoice(layout: "us"),
            timeZone: timeZonePopup.selectedItem?.representedObject as? String ?? "UTC"
        )
    }

    func controlTextDidChange(_ notification: Notification) { updateValidation() }

    private func updateValidation() {
        do {
            try draft.validate(confirmation: confirmationField.stringValue)
            validationLabel.stringValue = ""
            continueButton.isEnabled = true
        } catch {
            // No complaint before anything is typed in the field at fault.
            let quiet = passwordField.stringValue.isEmpty &&
                [.password, .passwordMismatch].contains(error as? FirstRunAnswers.Problem)
            validationLabel.textColor = .systemRed
            validationLabel.stringValue = quiet ? "" : error.localizedDescription
            continueButton.isEnabled = false
        }
    }

    @objc private func skip() { finish(.skip) }

    @objc private func cancel() { finish(.cancel) }

    @objc private func submit() {
        let answers = draft
        guard (try? answers.validate(confirmation: confirmationField.stringValue)) != nil else { return }
        finish(.answers(answers))
    }
}
