import Foundation
import Observation

@MainActor @Observable
final class UpdateModel {
    static let releasesURL = URL(string: "https://github.com/Lumen01/ProControllerCapture/releases")!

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
            guard let release = try await latestRelease() else {
                status = .noRelease
                return
            }
            guard let installed = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
                  let installedVersion = UpdateVersion(installed),
                  let latestVersion = UpdateVersion(release.tag) else { throw UpdateCheckError.invalidVersion }

            if latestVersion > installedVersion {
                status = .available(release.tag, release.url)
            } else {
                status = .upToDate
            }
        } catch {
            status = .failed((error as? UpdateCheckError)?.errorDescription ?? "无法连接 GitHub 发布页，请稍后重试。")
        }
    }

    private func latestRelease() async throws -> (tag: String, url: URL)? {
        var request = URLRequest(url: Self.releasesURL.appending(path: "latest"),
                                 cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.httpMethod = "HEAD"
        let (_, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, let url = http.url else {
            throw UpdateCheckError.requestFailed
        }

        if http.statusCode == 404 { return nil }
        guard http.statusCode == 200, url.host == Self.releasesURL.host else {
            throw UpdateCheckError.requestFailed
        }
        if url.path == Self.releasesURL.path { return nil }
        guard url.path.hasPrefix(Self.releasesURL.path + "/tag/") else {
            throw UpdateCheckError.requestFailed
        }
        return (url.lastPathComponent, url)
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
    case requestFailed
    case invalidVersion

    var errorDescription: String? {
        switch self {
        case .requestFailed: "无法读取 GitHub 发布信息，请稍后重试。"
        case .invalidVersion: "无法比较当前版本与发布版本。"
        }
    }
}
