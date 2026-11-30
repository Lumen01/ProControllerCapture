import Foundation
import Observation

@MainActor @Observable
final class UpdateModel {
    enum Status {
        case idle
        case checking
        case noRelease
        case upToDate
        case available(String, URL)
        case failed(String)

        var isChecking: Bool {
            if case .checking = self { return true }
            return false
        }
    }

    var automaticallyChecks = UserDefaults.standard.bool(forKey: "automaticallyChecksForUpdates") {
        didSet {
            UserDefaults.standard.set(automaticallyChecks, forKey: "automaticallyChecksForUpdates")
            scheduleAutomaticChecks()
        }
    }

    private(set) var status: Status = .idle
    @ObservationIgnored private var automaticCheck: Task<Void, Never>?

    func scheduleAutomaticChecks() {
        automaticCheck?.cancel()
        automaticCheck = nil
        guard automaticallyChecks else { return }

        automaticCheck = Task { [weak self] in
            while !Task.isCancelled {
                await self?.check()
                do {
                    try await Task.sleep(for: .seconds(86_400))
                } catch {
                    return
                }
            }
        }
    }

    func check() async {
        guard !status.isChecking else { return }
        status = .checking
        do {
            guard let tag = try await latestReleaseTag() else {
                status = .noRelease
                return
            }
            guard let installed = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
                  let installedVersion = UpdateVersion(installed),
                  let latestVersion = UpdateVersion(tag) else { throw UpdateCheckError.invalidVersion }

            if latestVersion > installedVersion {
                let releaseURL = URL(string: "https://github.com/Lumen01/ProControllerCapture/releases/tag/")!
                    .appending(path: tag)
                status = .available(tag, releaseURL)
            } else {
                status = .upToDate
            }
        } catch {
            status = .failed(error.localizedDescription)
        }
    }
}

struct UpdateVersion: Comparable {
    private let components: [Int]

    init?(_ value: String) {
        let version = value.hasPrefix("v") ? value.dropFirst() : value[...]
        guard version.wholeMatch(of: /[0-9]+\.[0-9]+\.[0-9]+/) != nil else { return nil }
        let components = version.split(separator: ".").compactMap { Int($0) }
        guard components.count == 3 else { return nil }
        self.components = components
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.components.lexicographicallyPrecedes(rhs.components)
    }
}

private enum UpdateCheckError: LocalizedError {
    case missingCLI
    case requestFailed
    case invalidVersion

    var errorDescription: String? {
        switch self {
        case .missingCLI: "请先安装 GitHub CLI 并登录有仓库访问权限的账户。"
        case .requestFailed: "无法读取更新信息。请检查网络及 GitHub CLI 的登录状态。"
        case .invalidVersion: "无法比较当前版本与发布版本。"
        }
    }
}

@concurrent private func latestReleaseTag() async throws -> String? {
    let process = Process()
    process.executableURL = URL(filePath: "/usr/bin/env")
    process.arguments = ["gh", "api", "--hostname", "github.com", "graphql", "-f",
                         #"query=query { repository(owner: "Lumen01", name: "ProControllerCapture") { latestRelease { tagName } } }"#,
                         "--jq", ".data.repository.latestRelease.tagName // empty"]
    var environment = ProcessInfo.processInfo.environment
    environment["PATH"] = [environment["PATH"] ?? "/usr/bin:/bin", "/opt/homebrew/bin", "/usr/local/bin"]
        .joined(separator: ":")
    environment["GH_PROMPT_DISABLED"] = "1"
    environment["GH_NO_UPDATE_NOTIFIER"] = "1"
    process.environment = environment

    let output = Pipe()
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    try process.run()
    let data = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()

    if process.terminationStatus == 127 { throw UpdateCheckError.missingCLI }
    guard process.terminationStatus == 0 else { throw UpdateCheckError.requestFailed }
    let tag = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    return tag.isEmpty ? nil : tag
}
