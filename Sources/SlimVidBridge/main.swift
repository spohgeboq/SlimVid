import AppKit
import Darwin
import Foundation
import Security

enum TokenManager {
    static var tokenFileURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport.appendingPathComponent("SlimVid/bridge.token", isDirectory: false)
    }

    static func loadOrCreateToken() throws -> String {
        let url = tokenFileURL
        let fm = FileManager.default
        let dir = url.deletingLastPathComponent()
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)

        if let existing = try? String(contentsOf: url, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines),
           existing.count >= 32 {
            return existing
        }

        var bytes = [UInt8](repeating: 0, count: 32)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        guard status == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
        let token = bytes.map { String(format: "%02x", $0) }.joined()
        try token.write(to: url, atomically: true, encoding: .utf8)
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path(percentEncoded: false))
        return token
    }
}

@main
struct SlimVidBridgeMain {
    static func main() {
        // Ignore SIGPIPE globally so closed Chrome SSE connections never kill the daemon.
        signal(SIGPIPE, SIG_IGN)

        let port: UInt16 = {
            if let env = ProcessInfo.processInfo.environment["SLIMVID_BRIDGE_PORT"],
               let parsed = UInt16(env), parsed >= 1024 {
                return parsed
            }
            return 17842
        }()

        // Initialize AppKit in accessory (LSUIElement) mode: zero Dock icon and zero menu bar,
        // while allowing non-activating Floating Pill HUD panels and NSOpenPanel to display cleanly.
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)

        do {
            let token = try TokenManager.loadOrCreateToken()
            let state = BridgeState()
            let server = LocalHTTPServer(port: port, authToken: token, state: state)
            try server.start()

            fputs("SlimVidBridge listening on http://127.0.0.1:\(port) (output: \(state.outputDirectory.path))\n", stderr)
            fflush(stderr)

            // Graceful shutdown on SIGINT / SIGTERM.
            signal(SIGINT, SIG_IGN)
            signal(SIGTERM, SIG_IGN)
            let sigQueue = DispatchQueue(label: "com.slimvid.bridge.signals")
            let intSource = DispatchSource.makeSignalSource(signal: SIGINT, queue: sigQueue)
            let termSource = DispatchSource.makeSignalSource(signal: SIGTERM, queue: sigQueue)
            let shutdownHandler: @Sendable () -> Void = {
                server.stop()
                state.shutdown()
                exit(0)
            }
            intSource.setEventHandler(handler: shutdownHandler)
            termSource.setEventHandler(handler: shutdownHandler)
            intSource.resume()
            termSource.resume()

            // Run full AppKit event loop (accessory/LSUIElement policy = no Dock icon, no menu bar)
            // so FloatingPillHUD animations, 5s auto-dismiss, swipe-right gestures, and buttons work natively.
            app.run()
        } catch {
            fputs("SlimVidBridge fatal error: \(error)\n", stderr)
            exit(1)
        }
    }
}
