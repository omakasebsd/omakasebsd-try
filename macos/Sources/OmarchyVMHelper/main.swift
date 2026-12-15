import AppKit
import Darwin
import Foundation

private var terminationSignalSources: [DispatchSourceSignal] = []

private func usage() -> Never {
    fputs("Usage: omakasebsd-vm-helper --run-qemu [--ephemeral | --reset-storage | --reset-storage-only] [GUEST_DIR] | --copy-vm SOURCE EMPTY_DESTINATION | --trash-vm SOURCE CONFIRMED_IDENTITY | --host-keyboard-geometry | --host-caps-lock-input | --host-display-points | --wait-for-qmp QEMU_PID SOCKET | --sparsify DISK | --bridge-network-link QEMU_PID QMP_SOCKET STATUS_FILE | --bridge-command-super QEMU_PID QMP_SOCKET | --download-factory DOWNLOAD_JSON DIRECTORY\n", stderr)
    exit(64)
}

private func effectiveArguments() -> [String] {
    let supplied = CommandLine.arguments.dropFirst().filter { !$0.hasPrefix("-psn_") }
    if !supplied.isEmpty {
        return Array(supplied)
    }
    return Bundle.main.bundleURL.pathExtension == "app" ? ["--run-qemu"] : []
}

private func failLaunch(_ error: Error, advice: String? = nil) -> Never {
    fputs("omakasebsd-vm-helper: \(error.localizedDescription)\n", stderr)
    MainActor.assumeIsolated { LaunchFailureAlert.present(error, advice: advice) }
    exit(1)
}

let arguments = effectiveArguments()
do {
    // Fetches and verifies the factory a download.json describes, as a
    // release app does on its first launch, without the UI.
    if arguments.first == "--download-factory" {
        guard arguments.count == 3,
              let data = FileManager.default.contents(atPath: arguments[1]),
              let manifest = FactoryDownloadManifest.decode(data) else { usage() }
        let directory = URL(fileURLWithPath: arguments[2], isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var reported = (FactoryDownloadProgress.Phase.waiting, -1)
        let url = try FactoryImageDownloader(manifest: manifest, directory: directory, reserveBytes: 0)
            .run { progress in
                guard (progress.phase, progress.percent) != reported else { return }
                reported = (progress.phase, progress.percent)
                print("\(progress.title) \(progress.percent)%")
                fflush(stdout)
            }
        print(url.path)
        exit(0)
    }
    if arguments.first == "--copy-vm" {
        guard arguments.count == 3 else { usage() }
        var previousPhase: VMTransferProgress.Phase?
        var lastEmission: TimeInterval = 0
        print(try VMWorkspaceTransfer.copy(from: arguments[1], to: arguments[2], progress: { update in
            let now = ProcessInfo.processInfo.systemUptime
            guard update.phase != previousPhase || now - lastEmission >= 0.2 || update.fraction == 1 else { return }
            previousPhase = update.phase
            lastEmission = now
            FileHandle.standardError.write(Data(update.line.utf8))
        }))
        exit(0)
    }
    if arguments.first == "--trash-vm" {
        guard arguments.count == 3 else { usage() }
        try VMWorkspaceTransfer.trash(arguments[1], expectedIdentity: arguments[2])
        exit(0)
    }
    if arguments.first == "--wait-for-qmp" {
        guard arguments.count == 3, let pid = Int32(arguments[1]), pid > 1 else { usage() }
        try QMPMonitorReadiness.wait(targetPID: pid, socketPath: arguments[2])
        exit(0)
    }

    if arguments.first == "--bridge-network-link" {
        guard arguments.count == 4, let pid = Int32(arguments[1]), pid > 1 else { usage() }
        try NetworkLinkBridge.run(targetPID: pid, qmpSocketPath: arguments[2], statusPath: arguments[3])
        exit(0)
    }

    if arguments.first == "--network-service-status" {
        print(MainActor.assumeIsolated { NetworkService.statusText })
        exit(0)
    }
    if arguments.first == "--network-service-register" {
        try MainActor.assumeIsolated { try NetworkService.prepare() }
        print(MainActor.assumeIsolated { NetworkService.statusText })
        exit(0)
    }
    if arguments.first == "--network-service-remove" || arguments.first == "--network-service-repair" {
        Task { @MainActor in
            do {
                if arguments.first == "--network-service-repair" {
                    try await NetworkService.repair()
                } else {
                    try await NetworkService.remove()
                }
                print(NetworkService.statusText)
                exit(0)
            } catch {
                fputs("Networking helper operation failed: \(error.localizedDescription)\n", stderr)
                exit(1)
            }
        }
        dispatchMain()
    }
    if arguments.first == "--sparsify" {
        guard arguments.count == 2 else { usage() }
        let punched = try SparseDiskZeroRanges.punch(path: arguments[1])
        print(punched)
        exit(0)
    }
    if arguments.first == "--bridge-command-super" {
        guard arguments.count == 3,
              let processIdentifier = Int32(arguments[1]),
              processIdentifier > 1 else { usage() }
        guard AXIsProcessTrusted() else {
            throw HelperError.io(
                "Accessibility permission is required for focused Command-key capture; grant it in System Settings, then retry"
            )
        }
        let bridge = try FocusedCommandSuperBridge(
            targetPID: processIdentifier,
            qmpSocketPath: arguments[2]
        )
        for signalNumber in [SIGINT, SIGTERM] {
            Darwin.signal(signalNumber, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: signalNumber, queue: .main)
            source.setEventHandler { bridge.stop() }
            source.resume()
            terminationSignalSources.append(source)
        }
        fputs("[input-bridge] Command is captured as guest Super only while QEMU pid \(processIdentifier) is focused.\n", stderr)
        try bridge.run()
        exit(0)
    }

    if arguments.first == "--host-caps-lock-input" {
        guard arguments.count == 1 else { usage() }
        print(HostCapsLockInput.detect())
        exit(0)
    }

    if arguments.first == "--host-display-points" {
        guard arguments.count == 1 else { usage() }
        print(MainActor.assumeIsolated { HostDisplayLayout.detectPoints() })
        exit(0)
    }

    if arguments.first == "--host-keyboard-geometry" {
        guard arguments.count == 1 else { usage() }
        do {
            fputs(try HostKeyboardGeometry.detect().rawValue + "\n", stdout)
            exit(0)
        } catch {
            fputs("unknown host Mac keyboard geometry\n", stderr)
            exit(1)
        }
    }

    if arguments.first == "--run-qemu" {
        guard let request = QEMUGPULaunchRequest(arguments: Array(arguments.dropFirst())) else {
            usage()
        }
        let launcher: URL
        let launcherArguments: [String]
        do {
            launcher = try QEMUGPULauncherPath.resolve()
        } catch {
            failLaunch(error, advice: LaunchFailureAlert.damagedAppAdvice)
        }
        do {
            launcherArguments = try request.validatedScriptArguments()
        } catch {
            failLaunch(error)
        }

        // The executable's top level starts on the process main thread. Make
        // that invariant explicit so the AppKit lifecycle stays MainActor
        // isolated while `NSApplication.run()` services its event loop.
        let status = MainActor.assumeIsolated { () -> Int32 in
            let application = NSApplication.shared
            application.setActivationPolicy(ApplicationPresentation.prelaunchActivationPolicy)
            let controller = VMApplicationController(
                launcherURL: launcher,
                initialArguments: launcherArguments
            )
            ApplicationPresentation.installMainMenu(
                in: application,
                applicationName: "Try OmakaseBSD",
                actionsTarget: controller
            )
            application.delegate = controller
            for signalNumber in [SIGHUP, SIGINT, SIGTERM] {
                Darwin.signal(signalNumber, SIG_IGN)
                let source = DispatchSource.makeSignalSource(
                    signal: signalNumber,
                    queue: .main
                )
                source.setEventHandler {
                    MainActor.assumeIsolated {
                        controller.handleTerminationSignal(signalNumber)
                    }
                }
                source.resume()
                terminationSignalSources.append(source)
            }
            application.run()
            return controller.exitStatus
        }
        exit(status)
    }

    usage()
} catch {
    fputs("omakasebsd-vm-helper: \(error.localizedDescription)\n", stderr)
    exit(1)
}
