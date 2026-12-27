//
//  CodexCLIClient.swift
//  Claude Usage
//
//  Asks the Codex CLI for its account and rate limits through `codex app-server`
//  (newline-delimited JSON-RPC over stdio). This works with every credential store,
//  including the keychain, whose item only the `codex` binary may read. Codex also
//  refreshes its own tokens this way.
//

import Foundation

nonisolated enum CodexCLIError: Error, Equatable {
    case notInstalled
    case notSignedIn
    case failed(String)
}

nonisolated struct CodexCLIAccount: Equatable, Sendable {
    var email: String?
    var planType: String?
}

nonisolated struct CodexCLIClient: Sendable {
    let executable: String
    var timeout: TimeInterval = 20

    /// How long to wait for the process to exit after closing stdin or terminating it.
    private static let exitGracePeriod: TimeInterval = 1
    private static let requestId = 2

    // MARK: - Requests

    /// The raw `account/rateLimits/read` result; see `CodexUsageResponse.init(appServerResult:)`.
    func rateLimits(home: CodexHome) async throws -> Data {
        try await call("account/rateLimits/read", params: nil, home: home)
    }

    /// The signed-in account, or nil when the folder has no login.
    func account(home: CodexHome) async throws -> CodexCLIAccount? {
        let data = try await call("account/read", params: ["refreshToken": false], home: home)
        let result = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard let account = result?["account"] as? [String: Any] else { return nil }
        return CodexCLIAccount(email: account["email"] as? String, planType: account["planType"] as? String)
    }

    private func call(_ method: String, params: [String: Bool]?, home: CodexHome) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(with: Result { try callBlocking(method, params: params, home: home) })
            }
        }
    }

    // MARK: - Process

    private func callBlocking(_ method: String, params: [String: Bool]?, home: CodexHome) throws -> Data {
        guard FileManager.default.isExecutableFile(atPath: executable) else { throw CodexCLIError.notInstalled }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = ["app-server"]
        process.environment = environment(for: home)
        process.currentDirectoryURL = URL(fileURLWithPath: "/")
        let input = Pipe()
        let output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }

        let deadline = Date().addingTimeInterval(timeout)
        do {
            try process.run()
        } catch {
            throw CodexCLIError.failed(error.localizedDescription)
        }

        // A write to a process that already exited must fail with EPIPE. The default
        // SIGPIPE would end the app.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        defer {
            // End of input is how the server is told to stop.
            try? input.fileHandleForWriting.close()
            if exited.wait(timeout: .now() + Self.exitGracePeriod) == .timedOut {
                process.terminate()
                if exited.wait(timeout: .now() + Self.exitGracePeriod) == .timedOut {
                    kill(process.processIdentifier, SIGKILL)
                }
            }
            // `readReply` is done with the descriptor by now. Without this the pipe
            // stays open until its FileHandle is deallocated.
            try? output.fileHandleForReading.close()
        }

        do {
            try input.fileHandleForWriting.write(contentsOf: requestLines(method, params: params))
        } catch {
            throw CodexCLIError.failed("codex app-server exited before it could be asked")
        }
        return try readReply(from: output.fileHandleForReading.fileDescriptor, deadline: deadline)
    }

    private func requestLines(_ method: String, params: [String: Bool]?) throws -> Data {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
        var request: [String: Any] = ["id": Self.requestId, "method": method]
        request["params"] = params
        let messages: [[String: Any]] = [
            ["id": 1, "method": "initialize",
             "params": ["clientInfo": ["name": "claude-usage-tracker", "version": version]]],
            ["method": "initialized"],
            request,
        ]
        var lines = Data()
        for message in messages {
            lines += try JSONSerialization.data(withJSONObject: message, options: [.sortedKeys, .withoutEscapingSlashes])
            lines.append(UInt8(ascii: "\n"))
        }
        return lines
    }

    /// Reads lines until the reply arrives. Uses `poll` so that a silent process, or a
    /// child that keeps stdout open, cannot block past the deadline.
    private func readReply(from descriptor: Int32, deadline: Date) throws -> Data {
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 65536)
        while true {
            let remaining = deadline.timeIntervalSinceNow
            guard remaining > 0 else { throw CodexCLIError.failed("codex app-server did not answer in time") }

            var target = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
            let ready = poll(&target, 1, Int32(min(remaining, 1) * 1000) + 1)
            if ready == 0 || (ready < 0 && errno == EINTR) { continue }
            let count = ready < 0 ? -1 : read(descriptor, &chunk, chunk.count)
            guard count > 0 else { throw CodexCLIError.failed("codex app-server exited without answering") }

            buffer.append(contentsOf: chunk[..<count])
            while let newline = buffer.firstIndex(of: UInt8(ascii: "\n")) {
                let line = Data(buffer[..<newline])
                buffer = Data(buffer[buffer.index(after: newline)...])
                if let reply = try reply(in: line) { return reply }
            }
        }
    }

    /// The result in `line` when it answers our request. Notifications, and the
    /// answer to `initialize`, are skipped. An error in either answer is thrown.
    private func reply(in line: Data) throws -> Data? {
        guard let message = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
              let id = message["id"] as? Int else { return nil }
        if let error = message["error"] as? [String: Any] {
            let text = error["message"] as? String ?? "unknown error"
            throw text.contains("authentication required") ? CodexCLIError.notSignedIn : .failed(text)
        }
        guard id == Self.requestId, let result = message["result"] as? [String: Any] else { return nil }
        return try JSONSerialization.data(withJSONObject: result)
    }

    /// The app's environment with `CODEX_HOME` set. PATH gains the executable's own
    /// folder and the usual install folders, because an npm-installed `codex` is a
    /// script that needs `node`. API key variables are dropped so that the answer is
    /// about the folder's login.
    private func environment(for home: CodexHome) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        let folder = (executable as NSString).deletingLastPathComponent
        env["PATH"] = [folder, "/opt/homebrew/bin", "/usr/local/bin", env["PATH"] ?? "/usr/bin:/bin"]
            .joined(separator: ":")
        env["CODEX_HOME"] = home.path
        env["OPENAI_API_KEY"] = nil
        env["CODEX_API_KEY"] = nil
        return env
    }
}

// MARK: - Locating codex

/// Finds the `codex` executable the same way the app finds `claude`.
enum CodexCLILocator {
    private static var locator = ClaudeBinaryLocator(
        candidates: {
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            return [
                "\(home)/.local/bin/codex",
                "\(home)/.codex/packages/standalone/current/bin/codex",
                "/opt/homebrew/bin/codex",
                "/usr/local/bin/codex",
            ]
        }(),
        isExecutable: { FileManager.default.isExecutableFile(atPath: $0) },
        shellLookup: { await ClaudeBinaryLocator.loginShellLookup(command: "codex") }
    )

    static func client() async throws -> CodexCLIClient {
        if let path = await locate() { return CodexCLIClient(executable: path) }
        throw CodexCLIError.notInstalled
    }

    private static func locate() async -> String? {
        // Works on a copy: two refreshes may be waiting on the lookup at once, and
        // both would otherwise hold mutating access to the stored locator.
        var copy = locator
        var path = await copy.locate()
        if let found = path, !FileManager.default.isExecutableFile(atPath: found) {
            // The cached copy was uninstalled or moved.
            copy.invalidate()
            path = await copy.locate()
        }
        locator = copy
        return path
    }
}

// MARK: - Decoding

extension CodexUsageResponse {
    /// Converts an `account/rateLimits/read` result, which holds the same data as
    /// `wham/usage` under different names. Returns nil without a `rateLimits` object.
    init?(appServerResult data: Data) {
        guard let result = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let limits = result["rateLimits"] as? [String: Any] else { return nil }

        func window(_ key: String) -> CodexRateWindow? {
            guard let window = limits[key] as? [String: Any] else { return nil }
            return CodexRateWindow(
                usedPercent: (window["usedPercent"] as? NSNumber)?.doubleValue ?? 0,
                resetAt: (window["resetsAt"] as? NSNumber)?.intValue,
                limitWindowSeconds: (window["windowDurationMins"] as? NSNumber).map { $0.intValue * 60 }
            )
        }

        self.init(
            planType: limits["planType"] as? String,
            rateLimit: CodexRateLimitDetails(primaryWindow: window("primary"), secondaryWindow: window("secondary")),
            credits: (limits["credits"] as? [String: Any]).map { credits in
                CodexCreditDetails(
                    hasCredits: credits["hasCredits"] as? Bool ?? false,
                    unlimited: credits["unlimited"] as? Bool ?? false,
                    balance: (credits["balance"] as? String).flatMap(Double.init)
                        ?? (credits["balance"] as? NSNumber)?.doubleValue
                )
            }
        )
    }
}
