import Foundation
import Darwin

/// Runs the bundled eboks-auth-mitid helper, which proxies the e-Boks and MitID
/// login on http://localhost:9999 so that it can register this Mac as a device.
final class AuthServer {
    static let shared = AuthServer()
    static let port: UInt16 = 9999
    private var process: Process?

    var url: URL { URL(string: "http://localhost:\(Self.port)/")! }

    func start() throws {
        stop()
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        p.arguments = [Paths.authScript]
        var env = ProcessInfo.processInfo.environment
        env["PERL5LIB"] = Paths.perlLib
        p.environment = env
        p.standardInput = FileHandle.nullDevice
        if let fh = try? FileHandle(forWritingTo: Paths.log) {
            fh.seekToEndOfFile(); p.standardOutput = fh; p.standardError = fh
        } else {
            p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        }
        try p.run()
        process = p
        for _ in 0..<50 {
            if Self.portOpen() { return }
            if !p.isRunning { break }
            Thread.sleep(forTimeInterval: 0.2)
        }
        throw NSError(domain: "PostBud", code: 1, userInfo: [NSLocalizedDescriptionKey:
            "The login helper did not start. Is something else using port 9999?"])
    }

    func stop() {
        if let p = process, p.isRunning { p.terminate() }
        process = nil
    }

    static func portOpen() -> Bool {
        let s = socket(AF_INET, SOCK_STREAM, 0)
        guard s >= 0 else { return false }
        defer { close(s) }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let r = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(s, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        return r == 0
    }
}
