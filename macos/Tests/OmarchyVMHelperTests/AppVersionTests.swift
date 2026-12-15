import Testing
@testable import OmarchyVMHelper

@Suite("App version label")
struct AppVersionTests {
    @Test("a release tag shows the version, anything else a development build of it")
    func label() {
        let release = ["CFBundleShortVersionString": "0.1.0", "TryOmakaseBSDBuildDescribe": "omakasebsd-v0.1.0"]
        #expect(AppVersion.label(info: release) == "Version 0.1.0")
        let commit = ["CFBundleShortVersionString": "0.1.0", "TryOmakaseBSDBuildDescribe": "2fb2e41-dirty"]
        #expect(AppVersion.label(info: commit) == "Development build · 0.1.0 (2fb2e41-dirty)")
        let upstream = ["CFBundleShortVersionString": "1.5.0", "TryOmakaseBSDBuildDescribe": "v1.5.0"]
        #expect(AppVersion.label(info: upstream) == "Development build · 1.5.0 (v1.5.0)")
        #expect(AppVersion.label(info: [:]) == "Development build")
    }
}
