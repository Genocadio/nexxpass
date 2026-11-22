import Darwin
import Foundation
import Security

/// NexxPass Native Messaging Host
///
/// Implements the Chrome/Firefox/Edge stdio Native Messaging protocol:
/// - Reads 4-byte little-endian UInt32 length + UTF-8 JSON from stdin
/// - Identifies and code-signature-verifies the calling parent browser process
/// - Relays requests to the running NexxPass macOS app via authenticated Unix domain socket
/// - Writes 4-byte little-endian UInt32 length + UTF-8 JSON to stdout
final class NativeMessagingHost {
    private static let maxMessageBytes = 1024 * 1024 // 1 MiB

    private let sessionId = UUID().uuidString
    private let callerBrowser: String
    private let callerDisplayName: String
    private let callerBundleId: String
    private let callerTeamId: String
    private let callerExtensionId: String
    private let callerOrigin: String

    init() {
        let info = Self.detectCaller()
        self.callerBrowser = info.browser
        self.callerDisplayName = info.displayName
        self.callerBundleId = info.bundleId
        self.callerTeamId = info.teamId
        self.callerExtensionId = info.extensionId
        self.callerOrigin = info.origin
    }

    /// Official Apple Developer Team IDs and bundle ID prefixes for known macOS browsers.
    /// Each browser/fork gets its own distinct `browserKey` and friendly `displayName`
    /// so approvals and pairing tokens remain isolated per browser.
    private static let pinnedBrowserIdentities: [(bundleIdPrefix: String, teamId: String, browserKey: String, displayName: String)] = [
        ("com.google.Chrome", "EQHXZ8M8AV", "chrome", "Google Chrome"),
        ("com.brave.Browser", "KL8N8XSYF4", "brave", "Brave"),
        ("com.microsoft.edgemac", "UBF8T346G9", "edge", "Microsoft Edge"),
        ("org.mozilla.firefox", "43AQ936H96", "firefox", "Mozilla Firefox"),
        ("org.mozilla.nightly", "43AQ936H96", "firefox", "Firefox Nightly"),
        ("org.mozilla.firefoxdeveloperedition", "43AQ936H96", "firefox", "Firefox Developer Edition"),
        ("app.zen-browser.zen", "9V5K9TP787", "zen", "Zen Browser"),
        ("com.vivaldi.Vivaldi", "457466739T", "vivaldi", "Vivaldi"),
        ("company.thebrowser.Browser", "S6N382Y83G", "arc", "Arc"),
        ("com.operasoftware.Opera", "A2P9LX4JPN", "opera", "Opera")
    ]

    private static func appDisplayName(fromExecutablePath path: String, fallbackBundleId: String) -> String {
        if let range = path.range(of: ".app/", options: .caseInsensitive) {
            let appBundlePath = String(path[..<range.upperBound].dropLast())
            if let bundle = Bundle(path: appBundlePath) {
                if let display = bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String, !display.isEmpty {
                    return display
                }
                if let name = bundle.object(forInfoDictionaryKey: "CFBundleName") as? String, !name.isEmpty {
                    return name
                }
            }
            let base = URL(fileURLWithPath: appBundlePath).deletingPathExtension().lastPathComponent
            if !base.isEmpty {
                return base
            }
        }
        return fallbackBundleId
    }

    private static func verifyAndIdentifyBrowserParent(
        ppid: pid_t,
        parentPath: String
    ) -> (browserKey: String, displayName: String, bundleId: String, teamId: String)? {
        guard ppid > 1, parentPath.lowercased().contains(".app/contents/") else {
            return nil
        }
        var anchorReq: SecRequirement?
        guard SecRequirementCreateWithString("anchor apple generic" as CFString, [], &anchorReq) == errSecSuccess else {
            return nil
        }
        let attrs: [CFString: Any] = [kSecGuestAttributePid: NSNumber(value: ppid)]
        var parentCodeRef: SecCode?
        guard SecCodeCopyGuestWithAttributes(nil, attrs as CFDictionary, [], &parentCodeRef) == errSecSuccess,
              let parentCode = parentCodeRef,
              SecCodeCheckValidity(parentCode, [], anchorReq) == errSecSuccess else {
            return nil
        }

        var staticCodeRef: SecStaticCode?
        guard SecCodeCopyStaticCode(parentCode, [], &staticCodeRef) == errSecSuccess,
              let staticCode = staticCodeRef else {
            return nil
        }

        var signingInfoRef: CFDictionary?
        let flags = SecCSFlags(rawValue: kSecCSSigningInformation)
        guard SecCodeCopySigningInformation(staticCode, flags, &signingInfoRef) == errSecSuccess,
              let signingInfo = signingInfoRef as? [String: Any],
              let bundleId = signingInfo[kSecCodeInfoIdentifier as String] as? String,
              !bundleId.isEmpty,
              let teamId = signingInfo[kSecCodeInfoTeamIdentifier as String] as? String,
              !teamId.isEmpty else {
            return nil
        }

        // Tier 1: Built-in pinned browsers with canonical key & friendly name.
        for entry in pinnedBrowserIdentities {
            if bundleId.hasPrefix(entry.bundleIdPrefix) && teamId == entry.teamId {
                return (entry.browserKey, entry.displayName, bundleId, teamId)
            }
        }

        // Tier 2: Any other Apple-signed `.app` browser fork (LibreWolf, Waterfox,
        // Floorp, Dia, Helium, Orion, etc.). BrowserExtensionManager will prompt
        // the user with the app's real name, Bundle ID, and Apple Team ID, then
        // pin `(bundleId, teamId, pairingHash)` on approval (TOFU).
        let displayName = appDisplayName(fromExecutablePath: parentPath, fallbackBundleId: bundleId)
        return (bundleId.lowercased(), displayName, bundleId, teamId)
    }

    private static func detectCaller() -> (
        browser: String,
        displayName: String,
        bundleId: String,
        teamId: String,
        extensionId: String,
        origin: String
    ) {
        var origin = ""
        var extensionId = ""

        for arg in CommandLine.arguments.dropFirst() {
            if arg.hasPrefix("chrome-extension://") || arg.hasPrefix("moz-extension://") {
                origin = arg
                if let url = URL(string: arg), let host = url.host, !host.isEmpty {
                    extensionId = host
                }
            } else if extensionId.isEmpty, arg.contains("@"), !arg.hasPrefix("/") {
                extensionId = arg
                origin = arg
            }
        }

        // Identify and verify parent browser process via proc_pidpath(getppid()) + Apple signature
        let ppid = getppid()
        var pathBuf = [CChar](repeating: 0, count: 4096)
        let len = proc_pidpath(ppid, &pathBuf, UInt32(pathBuf.count))
        let parentPath = len > 0 ? String(cString: pathBuf) : ""
        guard let verified = verifyAndIdentifyBrowserParent(ppid: ppid, parentPath: parentPath) else {
            return ("unknown", "", "", "", extensionId, origin)
        }

        return (verified.browserKey, verified.displayName, verified.bundleId, verified.teamId, extensionId, origin)
    }

    func run() {
        while let payload = readMessage() {
            let response = handleMessage(payload)
            writeMessage(response)
        }
    }

    private func readMessage() -> Data? {
        let stdinHandle = FileHandle.standardInput
        let lengthData = stdinHandle.readData(ofLength: 4)
        guard lengthData.count == 4 else {
            return nil // EOF
        }

        let length = lengthData.withUnsafeBytes { rawPtr -> UInt32 in
            rawPtr.load(as: UInt32.self).littleEndian
        }

        guard length > 0, Int(length) <= Self.maxMessageBytes else {
            return nil
        }

        var buffer = Data()
        buffer.reserveCapacity(Int(length))
        while buffer.count < Int(length) {
            let chunk = stdinHandle.readData(ofLength: Int(length) - buffer.count)
            if chunk.isEmpty {
                return nil
            }
            buffer.append(chunk)
        }
        return buffer
    }

    private func writeMessage(_ data: Data) {
        var length = UInt32(data.count).littleEndian
        let header = Data(bytes: &length, count: 4)
        let stdoutHandle = FileHandle.standardOutput
        stdoutHandle.write(header)
        stdoutHandle.write(data)
    }

    private static var candidateSocketPaths: [String] {
        let home: String
        if let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir {
            home = String(cString: dir)
        } else {
            home = NSHomeDirectory()
        }
        return [
            home + "/Library/Containers/com.nexxserve.nexxpass/Data/.nxp.sock",
            home + "/.nxp.sock"
        ]
    }

    private func handleMessage(_ payload: Data) -> Data {
        guard let jsonString = String(data: payload, encoding: .utf8),
              let requestObj = (try? JSONSerialization.jsonObject(with: payload)) as? [String: Any] else {
            return makeErrorResponse(
                id: "",
                code: "INVALID_JSON",
                message: "Malformed JSON request"
            )
        }

        let messageId = (requestObj["id"] as? String) ?? ""
        let action = (requestObj["action"] as? String) ?? ""
        let requestId = UUID().uuidString

        let envelope: [String: Any] = [
            "requestId": requestId,
            "payload": jsonString,
            "callerBrowser": callerBrowser,
            "callerDisplayName": callerDisplayName,
            "callerBundleId": callerBundleId,
            "callerTeamId": callerTeamId,
            "callerExtensionId": callerExtensionId,
            "callerOrigin": callerOrigin,
            "callerSessionId": sessionId
        ]

        guard let envelopeData = try? JSONSerialization.data(withJSONObject: envelope) else {
            return makeErrorResponse(
                id: messageId,
                code: "INTERNAL_ERROR",
                message: "Failed to encode native host envelope."
            )
        }

        for sockPath in Self.candidateSocketPaths {
            if let respData = sendOverUnixSocket(path: sockPath, frameData: envelopeData) {
                return respData
            }
        }

        // If NexxPass.app is not running yet and this is an interactive request,
        // launch NexxPass.app quietly in Menu Bar mode and wait for its socket.
        if action != "ping", launchNexxPassInBackground() {
            let deadline = Date().addingTimeInterval(6.0)
            while Date() < deadline {
                usleep(150_000)
                for sockPath in Self.candidateSocketPaths {
                    if let respData = sendOverUnixSocket(path: sockPath, frameData: envelopeData) {
                        return respData
                    }
                }
            }
        }

        return makeErrorResponse(
            id: messageId,
            code: "APP_NOT_RUNNING",
            message: "NexxPass desktop app did not respond. Ensure NexxPass is running."
        )
    }

    private func launchNexxPassInBackground() -> Bool {
        let executableURL = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
        // <...>/NexxPass.app/Contents/MacOS/nexxpass_native_host -> NexxPass.app
        let appBundleURL = executableURL
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        guard appBundleURL.pathExtension == "app",
              FileManager.default.fileExists(atPath: appBundleURL.path) else {
            return false
        }

        // Never auto-launch temporary Flutter/Xcode build-tree bundles: while `flutter run`
        // is rebuilding/starting, auto-launching `build/macos/Build/Products/.../NexxPass.app`
        // spawns a duplicate `--launched-at-login` session alongside the debugger session.
        if appBundleURL.path.contains("/build/macos/Build/Products/") ||
           appBundleURL.path.contains("/DerivedData/") {
            return false
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        proc.arguments = ["-g", "-j", "-a", appBundleURL.path, "--args", "--launched-at-login"]
        do {
            try proc.run()
            return true
        } catch {
            return false
        }
    }

    private func sendOverUnixSocket(path: String, frameData: Data) -> Data? {
        guard FileManager.default.fileExists(atPath: path) else {
            return nil
        }

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }

        var tv = timeval(tv_sec: 55, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        let pathBytes = Array(path.utf8CString)
        guard pathBytes.count <= maxLen else { return nil }
        withUnsafeMutableBytes(of: &addr.sun_path) { rawPtr in
            rawPtr.baseAddress?.copyMemory(from: pathBytes, byteCount: pathBytes.count)
        }

        let addrLen = socklen_t(MemoryLayout<sa_family_t>.size + pathBytes.count)
        let connectRes = withUnsafePointer(to: &addr) { ptr -> Int32 in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.connect(fd, sockPtr, addrLen)
            }
        }
        guard connectRes == 0 else { return nil }

        // Write 4-byte little-endian length + envelopeData
        var lenLE = UInt32(frameData.count).littleEndian
        var outbound = Data(bytes: &lenLE, count: 4)
        outbound.append(frameData)
        guard writeAll(fd: fd, data: outbound) else { return nil }

        // Read 4-byte little-endian length + response payload
        guard let header = readExact(fd: fd, count: 4) else { return nil }
        let respLen = header.withUnsafeBytes { $0.load(as: UInt32.self).littleEndian }
        guard respLen > 0, Int(respLen) <= Self.maxMessageBytes else { return nil }
        return readExact(fd: fd, count: Int(respLen))
    }

    private func writeAll(fd: Int32, data: Data) -> Bool {
        var sent = 0
        return data.withUnsafeBytes { rawPtr -> Bool in
            guard let base = rawPtr.baseAddress else { return false }
            while sent < data.count {
                let n = Darwin.write(fd, base.advanced(by: sent), data.count - sent)
                if n <= 0 { return false }
                sent += n
            }
            return true
        }
    }

    private func readExact(fd: Int32, count: Int) -> Data? {
        var buf = Data(count: count)
        var received = 0
        let ok = buf.withUnsafeMutableBytes { rawPtr -> Bool in
            guard let base = rawPtr.baseAddress else { return false }
            while received < count {
                let n = Darwin.read(fd, base.advanced(by: received), count - received)
                if n <= 0 { return false }
                received += n
            }
            return true
        }
        return ok ? buf : nil
    }

    private func makeErrorResponse(id: String, code: String, message: String) -> Data {
        let obj: [String: Any] = [
            "version": "1.0",
            "id": id,
            "success": false,
            "error": [
                "code": code,
                "message": message
            ],
            "timestamp": Int64(Date().timeIntervalSince1970 * 1000)
        ]
        return (try? JSONSerialization.data(withJSONObject: obj)) ?? Data("{}".utf8)
    }
}

NativeMessagingHost().run()
