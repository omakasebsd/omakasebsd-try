import AppKit
import Darwin
import Foundation

/// Whether the Mac's clipboard is shared with the guest. On by default.
struct ClipboardSharingPreferenceStore {
    static let key = "clipboardSharing"
    static let schemaVersion = 1

    private let storage: any LauncherSettingsStorage

    init(storage: any LauncherSettingsStorage) {
        self.storage = storage
    }

    func load() -> Bool {
        guard let data = storage.settingData(forKey: Self.key),
              let payload = try? JSONDecoder().decode(Payload.self, from: data),
              payload.schemaVersion == Self.schemaVersion else {
            return true
        }
        return payload.isEnabled
    }

    func save(_ isEnabled: Bool) {
        let payload = Payload(schemaVersion: Self.schemaVersion, isEnabled: isEnabled)
        guard let data = try? JSONEncoder().encode(payload) else { return }
        try? storage.setSettingData(data, forKey: Self.key)
    }

    private struct Payload: Codable {
        let schemaVersion: Int
        let isEnabled: Bool
    }
}

/// The messages of the clipboard channel, the same in both directions:
/// "OCB1", a type byte, the length as 4 bytes big-endian, then the text.
/// "T" carries UTF-8 text; "H", without text, is a hello. The app sends one
/// when it connects, the guest's side answers it and sends one when it
/// starts, and the app answers the guest's with its text. The guest's side
/// is try/clipboard.c in the OmakaseBSD repository.
enum ClipboardFrame {
    enum Message: Equatable {
        case text(String)
        case hello
    }

    static let magic = Array("OCB1".utf8)
    static let textType = UInt8(ascii: "T")
    static let helloType = UInt8(ascii: "H")
    static let headerLength = 9
    static let maximumTextBytes = 1 << 20

    static let hello = Data(magic + [helloType, 0, 0, 0, 0])

    static func encode(_ text: String) -> Data? {
        let body = Array(text.utf8)
        guard !body.isEmpty, body.count <= maximumTextBytes else { return nil }
        var frame = magic
        frame.append(textType)
        let length = UInt32(body.count)
        frame += [UInt8(length >> 24 & 0xff), UInt8(length >> 16 & 0xff),
                  UInt8(length >> 8 & 0xff), UInt8(length & 0xff)]
        frame += body
        return Data(frame)
    }

    /// Takes whole messages from the front of `buffer` and returns them.
    /// Bytes that do not start a message are skipped up to the next "O";
    /// empty text and text that is not UTF-8 are dropped.
    static func decode(_ buffer: inout [UInt8]) -> [Message] {
        var messages: [Message] = []
        while buffer.count >= headerLength {
            let length = Int(buffer[5]) << 24 | Int(buffer[6]) << 16 | Int(buffer[7]) << 8 | Int(buffer[8])
            let type = buffer[4]
            guard Array(buffer[0..<4]) == magic, type == textType || type == helloType,
                  length <= maximumTextBytes else {
                let next = buffer.dropFirst().firstIndex(of: UInt8(ascii: "O")) ?? buffer.count
                buffer.removeFirst(next)
                continue
            }
            guard buffer.count >= headerLength + length else { break }
            let body = buffer[headerLength..<(headerLength + length)]
            if type == helloType {
                messages.append(.hello)
            } else if length > 0, let text = String(bytes: body, encoding: .utf8) {
                messages.append(.text(text))
            }
            buffer.removeFirst(headerLength + length)
        }
        return messages
    }
}

/// Connects the Mac's general pasteboard with the guest's clipboard over
/// QEMU's clipboard socket (a private network of the guest's own, see
/// run-qemu-gpu.sh). Text only; the pasteboard is polled, as AppKit has no
/// change notification. Text a password manager marks as concealed or
/// transient stays on the Mac, and so does what was on the pasteboard when
/// sharing started, until it changes.
///
/// Bytes sent while nothing in the guest reads the port (it boots, or its
/// desktop is not up yet) are lost, so when the guest's side says hello,
/// it is sent the Mac's text again if that was copied since sharing
/// started. The guest's side may have started before the app connected
/// (sharing turned off and on), so the app says hello first.
@MainActor
final class ClipboardBridge {
    private static let pollInterval: TimeInterval = 0.5
    private static let skippedTypes = [
        NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"),
        NSPasteboard.PasteboardType("org.nspasteboard.TransientType"),
    ]

    private let pasteboard: NSPasteboard
    private let socketPath: String
    private var descriptor: Int32 = -1
    private var readSource: DispatchSourceRead?
    private var timer: Timer?
    private var received: [UInt8] = []
    private var lastChangeCount: Int
    private var startChangeCount: Int
    private var retryCount = 0
    private let writeQueue = DispatchQueue(label: "org.omakasebsd.try.clipboard-write")

    init(socketPath: String, pasteboard: NSPasteboard = .general) {
        self.socketPath = socketPath
        self.pasteboard = pasteboard
        // What is on the pasteboard before the VM starts stays on the Mac
        // until it changes.
        lastChangeCount = pasteboard.changeCount
        startChangeCount = lastChangeCount
    }

    func start() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: Self.pollInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        lastChangeCount = pasteboard.changeCount
        startChangeCount = lastChangeCount
        tick()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        disconnect()
    }

    private func tick() {
        if descriptor < 0 {
            // QEMU makes the socket as it starts; try for a while, then
            // now and then.
            retryCount += 1
            guard retryCount < 20 || retryCount % 20 == 0 else { return }
            connect()
            guard descriptor >= 0 else { return }
        }
        let changeCount = pasteboard.changeCount
        guard changeCount != lastChangeCount else { return }
        lastChangeCount = changeCount
        sendPasteboard()
    }

    private func sendPasteboard() {
        guard let types = pasteboard.types, !types.contains(where: Self.skippedTypes.contains),
              let text = pasteboard.string(forType: .string),
              let frame = ClipboardFrame.encode(text) else { return }
        send(frame)
    }

    private func connect() {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(socketPath.utf8)
        guard pathBytes.count < MemoryLayout.size(ofValue: address.sun_path) else {
            close(fd)
            return
        }
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            buffer.copyBytes(from: pathBytes)
        }
        let length = socklen_t(MemoryLayout<sockaddr_un>.size)
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, length) }
        }
        guard connected == 0 else {
            close(fd)
            return
        }
        var noSigPipe: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        // A guest that stops reading drops a message rather than holding
        // the writes behind it for good.
        var sendTimeout = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &sendTimeout, socklen_t(MemoryLayout<timeval>.size))
        descriptor = fd
        received.removeAll()
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.readAvailable() }
        }
        source.resume()
        readSource = source
        send(ClipboardFrame.hello)
    }

    private func disconnect() {
        readSource?.cancel()
        readSource = nil
        if descriptor >= 0 {
            let fd = descriptor
            descriptor = -1
            // A write in flight still owns the descriptor until it ends.
            writeQueue.async { close(fd) }
        }
        received.removeAll()
    }

    private func readAvailable() {
        guard descriptor >= 0 else { return }
        var chunk = [UInt8](repeating: 0, count: 65536)
        let count = read(descriptor, &chunk, chunk.count)
        guard count > 0 else {
            if count == 0 || (errno != EAGAIN && errno != EINTR) { disconnect() }
            return
        }
        received.append(contentsOf: chunk[0..<count])
        for message in ClipboardFrame.decode(&received) {
            switch message {
            case .hello:
                if pasteboard.changeCount != startChangeCount { sendPasteboard() }
            case .text(let text):
                pasteboard.clearContents()
                pasteboard.setString(text, forType: .string)
                // Our own change is not sent back.
                lastChangeCount = pasteboard.changeCount
            }
        }
        if received.count > ClipboardFrame.headerLength + ClipboardFrame.maximumTextBytes {
            received.removeAll()
        }
    }

    /// Writes off the main thread: a large text takes a moment to reach the
    /// guest, and a guest that is not reading must not stall the app.
    private func send(_ frame: Data) {
        let fd = descriptor
        writeQueue.async {
            var offset = 0
            frame.withUnsafeBytes { bytes in
                while offset < bytes.count {
                    let written = write(fd, bytes.baseAddress! + offset, bytes.count - offset)
                    if written < 0 {
                        if errno == EINTR { continue }
                        return
                    }
                    offset += written
                }
            }
        }
    }
}
