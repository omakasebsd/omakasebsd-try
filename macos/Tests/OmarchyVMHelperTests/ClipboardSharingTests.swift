import AppKit
import Foundation
import Testing
@testable import OmarchyVMHelper

@Suite("Clipboard sharing")
struct ClipboardSharingTests {
    @Test("A text message is the magic, its type, a big-endian length and the UTF-8 text")
    func encodesText() throws {
        let frame = try #require(ClipboardFrame.encode("kůň"))
        #expect(Array(frame) == Array("OCB1T".utf8) + [0, 0, 0, 5] + Array("kůň".utf8))
    }

    @Test("Empty text and text over 1 MiB are not sent")
    func refusesEmptyAndLongText() {
        #expect(ClipboardFrame.encode("") == nil)
        #expect(ClipboardFrame.encode(String(repeating: "a", count: 1 << 20)) != nil)
        #expect(ClipboardFrame.encode(String(repeating: "a", count: (1 << 20) + 1)) == nil)
    }

    @Test("Messages come out whole, also when they arrive in pieces")
    func decodesInPieces() throws {
        let first = try #require(ClipboardFrame.encode("one"))
        let second = try #require(ClipboardFrame.encode("dva, tri"))
        let all = Array(first) + Array(second)
        var buffer = Array(all[0..<5])
        #expect(ClipboardFrame.decode(&buffer).isEmpty)
        buffer += all[5..<15]
        #expect(ClipboardFrame.decode(&buffer) == [.text("one")])
        buffer += all[15...]
        #expect(ClipboardFrame.decode(&buffer) == [.text("dva, tri")])
        #expect(buffer.isEmpty)
    }

    @Test("The guest's hello, empty text and bytes out of place")
    func decodesHelloAndSkipsNoise() throws {
        var buffer = Array("noise".utf8) + Array("OCB1H".utf8) + [0, 0, 0, 0]
        buffer += Array("OCB1T".utf8) + [0, 0, 0, 0]
        buffer += Array("OCB1X".utf8) + [0, 0, 0, 1, 0x41]
        buffer += Array("OCB1T".utf8) + [0, 0, 0, 2, 0xff, 0xfe]
        buffer += Array(try #require(ClipboardFrame.encode("ok")))
        #expect(ClipboardFrame.decode(&buffer) == [.hello, .text("ok")])
        #expect(buffer.isEmpty)
    }

    @Test("A length over 1 MiB is not waited for")
    func skipsOverlongLength() throws {
        var buffer = Array("OCB1T".utf8) + [0, 0x10, 0, 1]
        buffer += Array(try #require(ClipboardFrame.encode("after")))
        #expect(ClipboardFrame.decode(&buffer) == [.text("after")])
    }

    @Test("Sharing is on until it is turned off, and stays off")
    func preference() throws {
        let suite = "ClipboardSharingTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        #expect(ClipboardSharingPreferenceStore(storage: defaults).load())
        ClipboardSharingPreferenceStore(storage: defaults).save(false)
        #expect(!ClipboardSharingPreferenceStore(storage: defaults).load())
        defaults.set(Data("junk".utf8), forKey: ClipboardSharingPreferenceStore.key)
        #expect(ClipboardSharingPreferenceStore(storage: defaults).load())
    }
}

@Suite("Clipboard hello")
struct ClipboardHelloTests {
    @Test("The app's hello is a message without text that decodes as a hello")
    func helloRoundTrip() {
        #expect(Array(ClipboardFrame.hello) == Array("OCB1H".utf8) + [0, 0, 0, 0])
        var buffer = Array(ClipboardFrame.hello)
        #expect(ClipboardFrame.decode(&buffer) == [.hello])
    }
}
