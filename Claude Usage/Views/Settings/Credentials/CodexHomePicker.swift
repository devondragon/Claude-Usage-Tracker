//
//  CodexHomePicker.swift
//  Claude Usage
//
//  Lists the Codex folders on this Mac with the account signed in to each, and lets
//  the user choose the one a profile tracks. Used by Settings and the setup wizard.
//

import AppKit
import Combine
import SwiftUI

// MARK: - Login state

/// The login found in one Codex folder.
enum CodexLogin: Equatable {
    case signedIn(email: String?)
    case notSignedIn
    /// The login could not be checked; carries the message to show.
    case unavailable(String)

    /// Reads `auth.json` when the folder uses it, and asks the Codex CLI otherwise.
    static func read(
        _ home: CodexHome,
        client: () async throws -> CodexCLIClient = { try await CodexCLILocator.client() }
    ) async -> CodexLogin {
        do {
            if home.usesAuthFile {
                return .signedIn(email: try CodexAuthService.shared.loadFromAuthFile(in: home).email)
            }
            guard let account = try await client().account(home: home) else { return .notSignedIn }
            return .signedIn(email: account.email)
        } catch CodexCLIError.notSignedIn {
            return .notSignedIn
        } catch let error as CodexCLIError {
            return .unavailable(CodexUsageProvider.appError(for: error).message)
        } catch {
            return .unavailable((error as? AppError)?.message ?? error.localizedDescription)
        }
    }

    var isSignedIn: Bool {
        if case .signedIn = self { return true }
        return false
    }
}

@MainActor
final class CodexHomeDirectory: ObservableObject {
    @Published private(set) var homes: [CodexHome] = []
    /// Missing while a folder is still being checked.
    @Published private(set) var logins: [CodexHome: CodexLogin] = [:]
    @Published private var activeReloads = 0
    var isLoading: Bool { activeReloads > 0 }

    func reload(including selection: CodexHome) async {
        // A profile switch can start a second reload while one is running; each one
        // must include its own profile's folder.
        activeReloads += 1
        defer { activeReloads -= 1 }
        homes = CodexHome.discover(including: [selection] + homes.filter { FileManager.default.fileExists(atPath: $0.path) })
        logins = [:]
        await withTaskGroup(of: (CodexHome, CodexLogin).self) { group in
            for home in homes {
                group.addTask { (home, await CodexLogin.read(home)) }
            }
            for await (home, login) in group { logins[home] = login }
        }
    }

    func add(_ home: CodexHome) async {
        if !homes.contains(home) { homes.append(home) }
        logins[home] = await CodexLogin.read(home)
    }
}

// MARK: - Picker

struct CodexHomePicker: View {
    @ObservedObject var directory: CodexHomeDirectory
    let selection: CodexHome
    /// Name of another profile that already tracks a folder.
    var owner: (CodexHome) -> String? = { _ in nil }
    let onSelect: (CodexHome) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.small) {
            ForEach(directory.homes) { home in
                row(home)
            }
            Button("codex.folder_choose".localized, action: chooseFolder)
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
    }

    private func row(_ home: CodexHome) -> some View {
        Button {
            onSelect(home)
        } label: {
            HStack(spacing: DesignTokens.Spacing.iconText) {
                Image(systemName: home == selection ? "largecircle.fill.circle" : "circle")
                    .font(.system(size: DesignTokens.Icons.standard))
                    .foregroundColor(home == selection ? .accentColor : .secondary)
                    .frame(width: DesignTokens.Spacing.iconFrame)

                VStack(alignment: .leading, spacing: 2) {
                    Text(home.displayPath)
                        .font(DesignTokens.Typography.monospaced)
                    loginText(home)
                        .font(DesignTokens.Typography.caption)
                        .foregroundColor(.secondary)
                }

                Spacer()

                if let owner = owner(home) {
                    Text("cc_accounts.used_by".localized(with: owner))
                        .font(DesignTokens.Typography.caption)
                        .foregroundColor(.secondary)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(home == selection ? .isSelected : [])
    }

    @ViewBuilder
    private func loginText(_ home: CodexHome) -> some View {
        switch directory.logins[home] {
        case .signedIn(let email): Text(email ?? "codex.connected".localized)
        case .notSignedIn: Text("codex.not_signed_in".localized)
        case .unavailable(let message): Text(message)
        case nil: ProgressView().controlSize(.mini)
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.showsHiddenFiles = true
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let home = CodexHome(url: url)
        Task {
            await directory.add(home)
            onSelect(home)
        }
    }
}
