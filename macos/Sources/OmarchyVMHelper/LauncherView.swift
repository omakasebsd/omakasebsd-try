import SwiftUI

/// The launcher's commands. `StartMenuWindow` owns the behavior; the views
/// only forward user intent.
@MainActor
struct LauncherActions {
    var launchOrDone: () -> Void = {}
    var launchAnyway: () -> Void = {}
    var dismissPermissionPrompt: () -> Void = {}
    var accessibilityAction: () -> Void = {}
    var chooseUSBDevice: () -> Void = {}
    var setUSBDeviceEnabled: (Bool) -> Void = { _ in }
    var configureNetwork: () -> Void = {}
    var configurePortForwarding: () -> Void = {}
    var configureResources: () -> Void = {}
    var manageStorage: () -> Void = {}
    var openStorageLocation: () -> Void = {}
    var setImmersive: (Bool) -> Void = { _ in }
    var setClipboardSharing: (Bool) -> Void = { _ in }
    var configureKeyboard: () -> Void = {}
    var setStartAutomatically: (Bool) -> Void = { _ in }
    var resetSettings: () -> Void = {}
    var restart: () -> Void = {}
    var shutDown: () -> Void = {}
}

extension LauncherPane {
    var icon: SettingIcon {
        switch self {
        case .home: .appIcon
        case .permissions: SettingIcon("hand.raised.fill", .blue)
        case .sharing: SettingIcon("cable.connector", .gray)
        case .network: SettingIcon("network", .blue)
        case .virtualMachine: SettingIcon("cpu", .purple)
        case .startup: SettingIcon("power", .gray)
        }
    }
}

extension LauncherAttentionItem {
    var icon: SettingIcon {
        switch kind {
        case .storage: SettingIcon("externaldrive.fill", .gray)
        case .network: SettingIcon("network", .blue)
        case .usb: SettingIcon("cable.connector", .gray)
        }
    }
}

struct LauncherView: View {
    @Bindable var state: LauncherState
    let actions: LauncherActions

    var body: some View {
        // A plain side-by-side layout instead of NavigationSplitView: the
        // split view's divider draws a hard dark line beside the content.
        HStack(spacing: 0) {
            LauncherSidebar(state: state, actions: actions)
                .frame(width: 220)
            VStack(spacing: 0) {
                header
                pane
                    // One continuous background behind the header and panes.
                    .scrollContentBackground(.hidden)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .windowBackgroundColor))
            .disabled(state.permissionRequestInFlight)
        }
        .ignoresSafeArea(.container, edges: .top)
        .frame(minWidth: 760, minHeight: 500)
        .sheet(isPresented: $state.permissionPromptPresented) {
            PermissionPromptSheet(state: state, actions: actions)
        }
    }

    /// The pane title shares the title bar row with the window buttons, with
    /// Launch one click away from every settings pane.
    private var header: some View {
        HStack(spacing: 12) {
            Text((state.selectedPane ?? .home).rawValue)
                .font(.title3.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            Spacer()
            if state.selectedPane != .home {
                if state.launchInProgress {
                    HStack(spacing: 8) {
                        Text(state.launchStatus).foregroundStyle(.secondary)
                        LaunchProgress(state: state, width: 80)
                    }
                    .accessibilityElement(children: .combine)
                } else {
                    Button(action: actions.launchOrDone) {
                        if state.isRunning {
                            Text("Done")
                        } else {
                            Label("Launch OmakaseBSD", systemImage: "play.fill")
                        }
                    }
                    .disabled(!state.launchEnabled)
                    .accessibilityIdentifier("toolbar-launch-button")
                }
            }
        }
        .padding(.horizontal, 28)
        .frame(height: 52)
    }

    @ViewBuilder private var pane: some View {
        switch state.selectedPane ?? .home {
        case .home:
            HomePane(state: state, actions: actions)
        case .permissions:
            Form { PermissionsSection(state: state, actions: actions) }.formStyle(.grouped)
        case .sharing:
            Form { SharingSection(state: state, actions: actions) }.formStyle(.grouped)
        case .network:
            Form { NetworkSection(state: state, actions: actions) }.formStyle(.grouped)
        case .virtualMachine:
            Form {
                VirtualMachineSection(state: state, actions: actions)
                ResetSection(state: state, actions: actions)
            }
            .formStyle(.grouped)
        case .startup:
            Form { StartupSection(state: state, actions: actions) }.formStyle(.grouped)
        }
    }
}

// MARK: - Sidebar

private struct LauncherSidebar: View {
    @Bindable var state: LauncherState
    let actions: LauncherActions

    var body: some View {
        List(selection: $state.selectedPane) {
            // Home stands apart from the settings panes, like the account row
            // atop System Settings.
            Section { row(.home) }
            Section {
                row(.permissions)
                row(.sharing)
                row(.network)
                row(.virtualMachine)
            }
            Section { row(.startup) }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .top, spacing: 0) { Color.clear.frame(height: 44) }
        .safeAreaInset(edge: .bottom, spacing: 0) { appVersion }
    }

    private var appVersion: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(state.appVersionLabel)
                .lineLimit(2)
                .truncationMode(.middle)
                .help(state.appVersionLabel)
                .accessibilityIdentifier("app-version")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }

    private func row(_ pane: LauncherPane) -> some View {
        Label {
            Text(pane.rawValue)
        } icon: {
            pane.icon.environment(\.settingIconSize, 20)
        }
        // Roomier rows than the default sidebar are easier to click.
        .padding(.vertical, 5)
        .badge(pane == .home ? 0 : state.attentionCount(for: pane))
        .tag(pane)
    }
}

// MARK: - Home

private struct HomePane: View {
    @Bindable var state: LauncherState
    let actions: LauncherActions

    var body: some View {
        Form {
            Section {
                HStack(alignment: .center, spacing: 22) {
                    AppIconTile(size: 104)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(state.productName)
                            .font(.system(size: 26, weight: .bold))
                            .accessibilityAddTraits(.isHeader)
                        status
                        HStack(spacing: 10) { homeActions }
                            .padding(.top, 10)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 14)
                .padding(.horizontal, 8)
            } footer: {
                SectionNote("OmakaseBSD starts with the screen locked. Unlock it with the password you chose, or with omakase if you skipped the questions.")
            }

            if state.accessibilityNeedsRegrant {
                Section {
                    SettingRow(
                        icon: SettingIcon("keyboard.fill", .orange),
                        title: "Shortcuts go to macOS",
                        detail: ["Without Accessibility, Super+Space and other system shortcuts reach macOS instead of OmakaseBSD."]
                    ) {
                        Button("Open Settings…", action: actions.accessibilityAction)
                            .accessibilityIdentifier("accessibility-regrant-button")
                    }
                } header: {
                    Text("Accessibility Is Off")
                } footer: {
                    SectionNote("After an update macOS still lists the old app but does not apply its permission to the new one. In System Settings › Privacy & Security › Accessibility, remove Try OmakaseBSD with the – button, then add it again or allow it when asked, and restart the app.")
                }
            }

            if !state.getStartedPermissions.isEmpty {
                Section {
                    PermissionRows(state: state, actions: actions, permissions: state.getStartedPermissions)
                } header: {
                    Text("Get Started")
                } footer: {
                    SectionNote("OmakaseBSD runs without this, but Command won’t work as Super inside it.")
                }
            }

            if !state.attentionItems.isEmpty {
                Section("Needs Attention") {
                    ForEach(state.attentionItems) { item in
                        SettingRow(icon: item.icon, title: item.title, detail: [item.detail]) {
                            Button("Review…") { state.selectedPane = item.pane }
                        }
                    }
                }
            }

            Section("Quick Settings") {
                SettingRow(
                    icon: SettingIcon("arrow.up.left.and.arrow.down.right", .black),
                    title: "Immersive Mode",
                    detail: [StartMenuPresentation.immersiveDetail(isEnabled: state.immersive)]
                ) {
                    LauncherSwitch("Immersive Mode", isOn: state.immersive, set: actions.setImmersive)
                }
                SettingRow(
                    icon: SettingIcon("cpu", .purple),
                    title: "Resources",
                    detail: [state.resourcesSummary]
                ) {
                    Button("Configure…", action: actions.configureResources)
                }
            }
            .disabled(!state.settingsEnabled)
        }
        .formStyle(.grouped)
    }

    @ViewBuilder private var status: some View {
        Group {
            if state.isRunning {
                if state.shutdownInProgress {
                    Text("Waiting for OmakaseBSD to shut down. Finish saving your work inside OmakaseBSD.")
                } else {
                    HStack(spacing: 6) {
                        Circle().fill(.green).frame(width: 7, height: 7)
                        Text("Running · some changes apply after a restart")
                    }
                }
            } else if state.launchInProgress {
                Text(state.launchStatus)
            } else if state.attentionItems.isEmpty {
                Text("Ready to launch")
            } else {
                Text("Ready to launch · review \(state.attentionItems.count == 1 ? "1 item" : "\(state.attentionItems.count) items") below")
            }
        }
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var homeActions: some View {
        if state.isRunning {
            Button("Done", action: actions.launchOrDone)
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
                .disabled(!state.launchEnabled)
                .accessibilityIdentifier("launch-button")
            Button("Restart OmakaseBSD…", action: actions.restart)
                .controlSize(.large)
                .disabled(!state.runningActionsEnabled)
                .accessibilityIdentifier("restart-vm-button")
            if state.canResetStorage {
                Button("Shut Down…", action: actions.shutDown)
                    .controlSize(.large)
                    .disabled(!state.runningActionsEnabled)
                    .accessibilityIdentifier("manage-vm-button")
            }
            if state.shutdownInProgress { ProgressView().controlSize(.small) }
        } else if state.launchInProgress {
            // The hidden button keeps the card the same height as before the launch.
            ZStack(alignment: .leading) {
                launchButton.hidden()
                LaunchProgress(state: state, width: 240)
            }
        } else {
            launchButton
                .keyboardShortcut(state.storageMoveInProgress ? nil : .defaultAction)
                .disabled(!state.launchEnabled)
                .accessibilityIdentifier("launch-button")
        }
    }

    private var launchButton: some View {
        Button(action: actions.launchOrDone) {
            Label("Launch OmakaseBSD", systemImage: "play.fill")
                .padding(.horizontal, 8)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.extraLarge)
    }
}

/// A bar with its measured amount while a launch step can be measured, and a
/// spinner while it can't. The status line names the step.
private struct LaunchProgress: View {
    let state: LauncherState
    let width: CGFloat

    var body: some View {
        HStack(spacing: 10) {
            if let fraction = state.launchFraction {
                ProgressView(value: fraction)
                    .frame(width: width)
                    .accessibilityLabel(state.launchStatus)
                    .accessibilityValue(state.launchCaption ?? "")
                if let caption = state.launchCaption {
                    Text(caption)
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
            } else {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel(state.launchStatus)
            }
        }
        .accessibilityIdentifier("launch-progress")
    }
}

/// A native switch that reports changes instead of owning the value, so a
/// refused or failed save leaves it showing the stored preference.
private struct LauncherSwitch: View {
    let title: String
    let isOn: Bool
    let set: (Bool) -> Void

    init(_ title: String, isOn: Bool, set: @escaping (Bool) -> Void) {
        self.title = title
        self.isOn = isOn
        self.set = set
    }

    var body: some View {
        Toggle(title, isOn: Binding(get: { isOn }, set: { value in
            // Leave the SwiftUI transaction before any confirmation runs modally.
            DispatchQueue.main.async { set(value) }
        }))
        .labelsHidden()
        .toggleStyle(.switch)
        .controlSize(.mini)
        // The mini switch offers no press action to accessibility clients,
        // so VoiceOver, Switch Control and UI scripting could not flip it.
        .accessibilityAction {
            DispatchQueue.main.async { set(!isOn) }
        }
    }
}

// MARK: - Permissions

private struct PermissionsSection: View {
    let state: LauncherState
    let actions: LauncherActions

    var body: some View {
        Section {
            SettingRow(
                icon: SettingIcon("accessibility", .blue),
                title: "Accessibility",
                detail: [state.accessibility.detail]
            ) {
                PermissionControl(presentation: state.accessibility, action: actions.accessibilityAction)
            }
        } footer: {
            SectionNote("Change this anytime in System Settings › Privacy & Security.")
        }
    }
}

/// Requests that bring the Mac keyboard into OmakaseBSD, shared by Home and the
/// first-launch prompt.
private struct PermissionRows: View {
    let state: LauncherState
    let actions: LauncherActions
    let permissions: [LauncherPermission]

    var body: some View {
        ForEach(permissions) { permission in
            switch permission {
            case .accessibility:
                SettingRow(
                    icon: SettingIcon("keyboard.fill", .blue),
                    title: "Accessibility",
                    detail: ["Use Super shortcuts and your full Mac keyboard inside OmakaseBSD."]
                ) {
                    PermissionControl(presentation: state.accessibility, action: actions.accessibilityAction)
                }
            }
        }
    }
}

/// Offered once, on the first launch that still has unanswered permissions.
private struct PermissionPromptSheet: View {
    let state: LauncherState
    let actions: LauncherActions

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 8) {
                AppIconTile(size: 64)
                    .accessibilityHidden(true)
                Text("Get the Full Experience")
                    .font(.title2.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Text("Allow Accessibility so Command works as Super inside OmakaseBSD. You can change it anytime in Permissions.")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 32)
            .padding(.top, 28)

            Form {
                Section {
                    PermissionRows(state: state, actions: actions, permissions: LauncherPermission.allCases)
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)
            .scrollContentBackground(.hidden)
            .frame(height: 90)

            HStack {
                Button("Cancel", action: actions.dismissPermissionPrompt)
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button(state.pendingPermissions.isEmpty ? "Launch OmakaseBSD" : "Launch Anyway", action: actions.launchAnyway)
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("permission-prompt-launch")
            }
            .controlSize(.large)
            .padding(.horizontal, 20)
            .padding(.bottom, 20)
        }
        .frame(width: 520)
        .disabled(state.permissionRequestInFlight)
    }
}

private struct PermissionControl: View {
    let presentation: StartMenuPermissionPresentation
    var waiting = false
    let action: () -> Void

    var body: some View {
        if presentation.isGranted {
            StatusLabel(text: "Allowed", symbol: "checkmark.circle.fill", color: .green)
        } else if waiting {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Waiting").foregroundStyle(.secondary)
            }
        } else if let title = presentation.actionTitle {
            Button(title == "Open Settings" ? "Open Settings…" : title, action: action)
        } else {
            StatusLabel(text: "Unavailable", symbol: "lock.fill", color: .secondary)
        }
    }
}

// MARK: - Sharing

private struct SharingSection: View {
    let state: LauncherState
    let actions: LauncherActions

    var body: some View {
        Section {
            SettingRow(
                icon: SettingIcon("cable.connector", .gray),
                title: "USB Device",
                badge: "Experimental",
                detail: state.usbDevice.compactDetailLines ?? [state.usbDevice.detail]
            ) {
                Button("Choose…", action: actions.chooseUSBDevice)
                    .disabled(!state.usbDevice.actionsEnabled)
                if state.usbDevice.toggleActionTitle != nil {
                    LauncherSwitch(
                        "USB Device",
                        isOn: state.usbDeviceState.isEnabled,
                        set: actions.setUSBDeviceEnabled
                    )
                }
            }
        } footer: {
            SectionNote("Changes apply the next time OmakaseBSD starts.")
        }
        .disabled(!state.settingsEnabled)
    }
}

// MARK: - Network

private struct NetworkSection: View {
    let state: LauncherState
    let actions: LauncherActions

    var body: some View {
        Section {
            SettingRow(
                icon: SettingIcon("network", .blue),
                title: "Network",
                detail: [state.networkDetail],
                warning: state.networkWarning
            ) {
                Button("Configure…", action: actions.configureNetwork)
            }

            SettingRow(
                icon: SettingIcon("arrow.left.arrow.right", .indigo),
                title: "Port Forwarding",
                detail: state.networkIsBridged
                    ? ["Inactive in bridged mode. Your saved rules are kept."]
                    : state.portForwarding.compactDetailLines ?? [state.portForwarding.detail]
            ) {
                if !state.networkIsBridged, state.portCount > 0 {
                    Text(state.portCount == 1 ? "1 Port" : "\(state.portCount) Ports")
                        .foregroundStyle(.secondary)
                }
                Button("Configure…", action: actions.configurePortForwarding)
                    .disabled(state.networkIsBridged)
            }
        } footer: {
            SectionNote("Changes apply the next time OmakaseBSD starts.")
        }
        .disabled(!state.settingsEnabled)
    }
}

// MARK: - Virtual machine

private struct VirtualMachineSection: View {
    let state: LauncherState
    let actions: LauncherActions

    var body: some View {
        Section {
            SettingRow(
                icon: SettingIcon("cpu", .purple),
                title: "Resources",
                detail: [state.resourcesSummary]
            ) {
                if state.resourcesAreDefault {
                    Text("Default").foregroundStyle(.secondary)
                }
                Button("Configure…", action: actions.configureResources)
                    .disabled(!state.settingsEnabled)
            }

            if let storage = state.storage {
                SettingRow(
                    icon: SettingIcon(storage.isExternal ? "externaldrive.fill" : "internaldrive.fill", .gray),
                    title: "Selected VM",
                    detail: storage.lines,
                    warning: storage.problem
                ) {
                    if storage.canOpenInFinder {
                        Button(action: actions.openStorageLocation) {
                            Image(systemName: "arrow.forward.circle.fill")
                        }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                        .help("Show in Finder")
                        .accessibilityLabel("Open in Finder")
                    }
                    Button("Manage…", action: actions.manageStorage)
                        .disabled(!state.manageStorageEnabled)
                }
            }
        } footer: {
            SectionNote("Resource changes apply the next time OmakaseBSD starts.")
        }
    }
}

// MARK: - Startup

private struct StartupSection: View {
    let state: LauncherState
    let actions: LauncherActions

    var body: some View {
        Section {
            SettingRow(
                icon: SettingIcon("arrow.up.left.and.arrow.down.right", .black),
                title: "Immersive Mode",
                detail: [StartMenuPresentation.immersiveDetail(isEnabled: state.immersive)]
            ) {
                LauncherSwitch("Immersive Mode", isOn: state.immersive, set: actions.setImmersive)
            }

            SettingRow(
                icon: SettingIcon("doc.on.clipboard", .blue),
                title: "Share Clipboard",
                detail: [StartMenuPresentation.clipboardSharingDetail(isEnabled: state.clipboardSharing)]
            ) {
                LauncherSwitch("Share Clipboard", isOn: state.clipboardSharing, set: actions.setClipboardSharing)
            }

            SettingRow(
                icon: SettingIcon("keyboard", .gray),
                title: "Keyboard",
                detail: [state.keyboardRouting]
            ) {
                if state.keyboardRoutingIsDefault {
                    Text("Default").foregroundStyle(.secondary)
                }
                Button("Configure…", action: actions.configureKeyboard)
            }

            SettingRow(
                icon: SettingIcon("forward.fill", .orange),
                title: "Skip Launcher",
                detail: ["Launch OmakaseBSD with your saved settings. Hold Option while opening the app to show the launcher."]
            ) {
                LauncherSwitch("Skip Launcher", isOn: state.startAutomatically, set: actions.setStartAutomatically)
            }
        }
        .disabled(!state.settingsEnabled)
    }
}

// MARK: - Reset

private struct ResetSection: View {
    let state: LauncherState
    let actions: LauncherActions

    var body: some View {
        Section {
            SettingRow(
                icon: SettingIcon("arrow.counterclockwise", .gray),
                title: "Reset Settings",
                detail: ["Return every launcher setting to its default. Your VM and its files are kept."]
            ) {
                Button("Reset Settings…", action: actions.resetSettings)
                    .disabled(!state.settingsEnabled)
                    .accessibilityIdentifier("reset-settings-button")
            }
        } footer: {
            SectionNote("To start over with a fresh OmakaseBSD, delete the VM in Manage VMs.")
        }
    }
}
