import Testing
@testable import OmarchyVMHelper

@Suite("Start menu presentation")
struct StartMenuPresentationTests {
    @Test("only a failed launch before the VM starts is a startup failure")
    func startupFailure() {
        #expect(VMExitPresentationDecision.make(status: 1, reachedVirtualMachineStart: false, wasStopping: false)
            .showsStartupFailure)
        #expect(!VMExitPresentationDecision.make(status: 0, reachedVirtualMachineStart: false, wasStopping: false)
            .showsStartupFailure)
        #expect(!VMExitPresentationDecision.make(status: 1, reachedVirtualMachineStart: true, wasStopping: false)
            .showsStartupFailure)
        #expect(!VMExitPresentationDecision.make(status: 1, reachedVirtualMachineStart: false, wasStopping: true)
            .showsStartupFailure)
    }

    @Test("port summary covers empty, single, and multiple mappings")
    func portForwardingStates() {
        let empty = StartMenuPresentation.portForwarding(mappings: [])
        #expect(!empty.isGranted)
        #expect(empty.compactDetailLines == nil)

        let single = StartMenuPresentation.portForwarding(mappings: [
            PortForwardMapping(hostPort: 2222, guestPort: 22, protocol: .tcp),
        ])
        #expect(single.isGranted)
        #expect(single.grantedStatusLabel == "●  1 Port")
        #expect(single.compactDetailLines == [
            "Mac: localhost:2222",
            "OmakaseBSD: port 22 · TCP",
        ])

        let multiple = StartMenuPresentation.portForwarding(mappings: [
            PortForwardMapping(hostPort: 8080, guestPort: 3000, protocol: .tcp),
            PortForwardMapping(hostPort: 5353, guestPort: 5353, protocol: .udp),
        ])
        #expect(multiple.isGranted)
        #expect(multiple.grantedStatusLabel == "●  2 Ports")
        #expect(multiple.compactDetailLines == [
            "2 localhost mappings",
            "Available only on this Mac",
        ])
    }

    @Test("immersive guidance distinguishes windowed and fullscreen launch")
    func immersiveGuidance() {
        #expect(StartMenuPresentation.immersiveDetail(isEnabled: true)
            == "OmakaseBSD opens Full Screen with the Mac menu bar and Dock hidden. To leave, rest the pointer at the top edge.")
        #expect(StartMenuPresentation.immersiveDetail(isEnabled: false)
            == "OmakaseBSD opens in a window with the Mac menu bar and Dock available.")
    }
}
