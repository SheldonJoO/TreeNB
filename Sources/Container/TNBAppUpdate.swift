import Foundation
import Combine
import CryptoKit
import SideSign
import UIKit

enum TNBAppUpdate {
    static let manifestURL = URL(string: "https://treenb.idoer.help/updates/latest.json")!
    static let maximumPackageSize: Int64 = 1_073_741_824
    static let maximumManifestSize = 131_072
    static let maximumArchiveEntries = 100_000
    static let maximumExpandedSize: Int64 = 2_147_483_648

    struct Release: Codable, Sendable {
        let schemaVersion: Int
        let channel: String
        let bundleIdentifier: String
        let displayName: String
        let version: String
        let systemVersion: String
        let build: String
        let minimumOSVersion: String
        let releasedAt: String
        let installMode: String
        let packageType: String
        let downloadUrl: URL
        let sha256: String
        let size: Int64
        let notes: [String]

        func validated() throws -> Release {
            guard schemaVersion == 1, channel == "stable" else {
                throw TNBAppUpdateError.invalidManifest("更新服务协议或发布渠道不受支持")
            }
            guard bundleIdentifier == Bundle.main.bundleIdentifier else {
                throw TNBAppUpdateError.invalidManifest("更新包不属于当前 TreeNB")
            }
            guard installMode == "resign_and_install", packageType == "unsigned_ipa" else {
                throw TNBAppUpdateError.invalidManifest("更新安装方式不受支持")
            }
            guard downloadUrl.scheme?.lowercased() == "https", downloadUrl.host?.isEmpty == false,
                  downloadUrl.user == nil, downloadUrl.password == nil else {
                throw TNBAppUpdateError.invalidManifest("更新下载地址必须是不含凭据的 HTTPS 地址")
            }
            guard Int(build) != nil, build.count <= 32, !version.isEmpty, version.count <= 100,
                  !systemVersion.isEmpty, systemVersion.count <= 100, !displayName.isEmpty, displayName.count <= 100,
                  !notes.isEmpty, notes.count <= 50, notes.allSatisfy({ !$0.isEmpty && $0.count <= 2_000 }),
                  Self.isSupportedOS(minimumOSVersion), Self.parseDate(releasedAt) != nil else {
                throw TNBAppUpdateError.invalidManifest("版本、系统要求、发布日期或更新说明无效")
            }
            guard size > 0, size <= maximumPackageSize,
                  sha256.count == 64, sha256.allSatisfy({ $0.isHexDigit && !$0.isUppercase }) else {
                throw TNBAppUpdateError.invalidManifest("安装包大小或 SHA256 无效")
            }
            return self
        }

        var releaseDate: Date? { Self.parseDate(releasedAt) }

        static func parseDate(_ value: String) -> Date? {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = formatter.date(from: value) { return date }
            formatter.formatOptions = [.withInternetDateTime]
            return formatter.date(from: value)
        }

        static func isSupportedOS(_ value: String) -> Bool {
            let required = value.split(separator: ".").compactMap { Int($0) }
            guard required.count >= 2, required.allSatisfy({ $0 >= 0 }) else { return false }
            let current = ProcessInfo.processInfo.operatingSystemVersion
            for (actual, minimum) in zip([current.majorVersion, current.minorVersion, current.patchVersion], required) {
                if actual != minimum { return actual > minimum }
            }
            return true
        }

        static func buildNumber(_ bundle: Bundle = .main) -> Int {
            Int(bundle.infoDictionary?["CFBundleVersion"] as? String ?? "") ?? 0
        }
    }

    enum UpdateError: LocalizedError {
        case invalidResponse
        case invalidManifest(String)
        case network(String)
        case verification(String)
        case prerequisites([String])
        case install(String)

        var errorDescription: String? {
            switch self {
            case .invalidResponse: return "更新服务器返回了无效响应。"
            case .invalidManifest(let message): return message
            case .network(let message): return "无法获取更新：\(message)"
            case .verification(let message): return "更新包校验失败：\(message)"
            case .prerequisites(let items): return "缺少安装条件：\(items.joined(separator: "、"))"
            case .install(let message): return "安装失败：\(message)"
            }
        }
    }

    static func fetchRelease() async throws -> Release {
        let session = secureSession()
        var request = URLRequest(url: manifestURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.httpMethod = "GET"
        request.setValue("TreeNB", forHTTPHeaderField: "User-Agent")
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw UpdateError.network(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw UpdateError.invalidResponse
        }
        guard data.count <= maximumManifestSize else {
            throw UpdateError.invalidManifest("更新清单过大")
        }
        do {
            return try JSONDecoder().decode(Release.self, from: data).validated()
        } catch let error as UpdateError {
            throw error
        } catch {
            throw UpdateError.invalidManifest("无法读取更新清单：\(error.localizedDescription)")
        }
    }

    static func download(_ release: Release, progress: @escaping (Double) -> Void) async throws -> URL {
        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent("TreeNB-Update-\(UUID().uuidString).ipa")
        do {
            let session = secureSession()
            var request = URLRequest(url: release.downloadUrl, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
            request.httpMethod = "GET"
            request.setValue("TreeNB", forHTTPHeaderField: "User-Agent")
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                throw UpdateError.invalidResponse
            }
            guard FileManager.default.createFile(atPath: destination.path, contents: nil) else {
                throw UpdateError.network("无法创建临时文件")
            }
            let handle = try FileHandle(forWritingTo: destination)
            defer { try? handle.close() }

            var hash = SHA256()
            var buffer = Data()
            var received: Int64 = 0
            for try await byte in bytes {
                try Task.checkCancellation()
                received += 1
                guard received <= release.size else { throw UpdateError.verification("文件大小超过服务器声明") }
                buffer.append(byte)
                if buffer.count >= 262_144 {
                    hash.update(data: buffer)
                    try handle.write(contentsOf: buffer)
                    buffer.removeAll(keepingCapacity: true)
                    await MainActor.run { progress(Double(received) / Double(release.size)) }
                }
            }
            hash.update(data: buffer)
            try handle.write(contentsOf: buffer)
            try handle.synchronize()
            guard received == release.size else {
                throw UpdateError.verification("文件大小不完整（\(received) / \(release.size) 字节）")
            }
            let digest = hash.finalize().map { String(format: "%02x", $0) }.joined()
            guard digest == release.sha256 else {
                throw UpdateError.verification("SHA256 不匹配")
            }
            return destination
        } catch {
            try? FileManager.default.removeItem(at: destination)
            if let updateError = error as? UpdateError { throw updateError }
            if error is CancellationError { throw error }
            throw UpdateError.network(error.localizedDescription)
        }
    }

    static func validatePackage(at url: URL, release: Release) async throws {
        try await Task.detached(priority: .userInitiated) {
            let reader = try Archive.Reader.open(at: url)
            let entries = try reader.entries()
            guard !entries.isEmpty, entries.count <= maximumArchiveEntries else {
                throw UpdateError.verification("安装包条目数量无效")
            }

            var paths = Set<String>()
            var apps = Set<String>()
            var expandedSize: Int64 = 0
            for entry in entries {
                guard entry.uncompressedSize >= 0, entry.compressedSize >= 0,
                      entry.uncompressedSize <= maximumExpandedSize,
                      Self.isSafeEntry(entry) else {
                    throw UpdateError.verification("安装包包含不安全路径或链接")
                }
                expandedSize += entry.uncompressedSize
                guard expandedSize <= maximumExpandedSize else {
                    throw UpdateError.verification("安装包解压后体积过大")
                }
                let path = Self.normalizedPath(entry.filename)
                guard paths.insert(path).inserted else {
                    throw UpdateError.verification("安装包包含重复路径")
                }
                let components = path.split(separator: "/").map(String.init)
                if components.count >= 2, components[0] == "Payload", components[1].hasSuffix(".app") {
                    apps.insert(components[1])
                }
            }
            guard apps.count == 1, let appName = apps.first else {
                throw UpdateError.verification("安装包必须恰好包含一个 Payload/*.app")
            }

            let prefix = "Payload/\(appName)"
            guard let infoEntry = entries.first(where: { Self.normalizedPath($0.filename) == "\(prefix)/Info.plist" }) else {
                throw UpdateError.verification("安装包缺少 Info.plist")
            }
            try reader.goToFirstFile()
            repeat {
                if Self.normalizedPath(try reader.currentFilename()) == "\(prefix)/Info.plist" { break }
            } while reader.goToNextFile()
            let infoData = try reader.readCurrentFile()
            guard infoData.count <= 2_097_152,
                  let info = try PropertyListSerialization.propertyList(from: infoData, options: [], format: nil) as? [String: Any] else {
                throw UpdateError.verification("Info.plist 无效")
            }
            guard info["CFBundleIdentifier"] as? String == Bundle.main.bundleIdentifier,
                  info["CFBundleVersion"] as? String == release.build,
                  info["CFBundleShortVersionString"] as? String == release.systemVersion,
                  info["MinimumOSVersion"] as? String == release.minimumOSVersion,
                  let executable = info["CFBundleExecutable"] as? String,
                  !executable.isEmpty, !executable.contains("/"), !executable.contains("..") else {
                throw UpdateError.verification("安装包标识、构建号、系统要求或可执行文件名不匹配")
            }

            let executablePath = "\(prefix)/\(executable)"
            guard entries.contains(where: { Self.normalizedPath($0.filename) == executablePath && !$0.isDirectory }) else {
                throw UpdateError.verification("安装包缺少主程序")
            }
            try reader.goToFirstFile()
            repeat {
                if Self.normalizedPath(try reader.currentFilename()) == executablePath { break }
            } while reader.goToNextFile()
            let executableData = try reader.readCurrentFile()
            guard executableData.count >= 8 else { throw UpdateError.verification("主程序无效") }
            let magic = executableData.prefix(4).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
            let cpu = executableData.dropFirst(4).prefix(4).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
            guard magic == 0xfeedfacf, cpu == 0x0100000c else {
                throw UpdateError.verification("主程序不是 arm64 Mach-O")
            }
        }.value
    }

    static func secureSession() -> URLSession {
        URLSession(configuration: .ephemeral, delegate: SecureRedirectDelegate(), delegateQueue: nil)
    }

    static func isSafeEntry(_ entry: Archive.Entry) -> Bool {
        let name = entry.filename
        guard !name.contains("\\"), !name.contains("\0"), !name.hasPrefix("/") else { return false }
        let mode = (entry.externalAttributes >> 16) & 0o170000
        guard mode == 0 || mode == 0o100000 || mode == 0o040000 else { return false }
        guard entry.compressionMethod == 0 || entry.compressionMethod == 8 else { return false }
        return !name.split(separator: "/").contains("..")
    }

    static func normalizedPath(_ name: String) -> String {
        name.split(separator: "/").filter { !$0.isEmpty && $0 != "." }.joined(separator: "/")
    }
}

@MainActor
final class TNBAppUpdateStore: ObservableObject {
    enum Phase: Equatable {
        case idle, checking, available, current, downloading, verifying, installing, completed, failed
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var release: Release?
    @Published private(set) var message = "点击检查更新，只读取 TreeNB 官方更新清单。"
    @Published private(set) var progress: Double?
    @Published private(set) var lastChecked: Date?

    var isBusy: Bool {
        [.checking, .downloading, .verifying, .installing].contains(phase)
    }

    var currentBuild: Int { TNBAppUpdate.Release.buildNumber() }

    func check() async {
        guard !isBusy else { return }
        phase = .checking
        message = "正在检查官方更新服务…"
        progress = nil
        do {
            let release = try await TNBAppUpdate.fetchRelease()
            self.release = release
            lastChecked = Date()
            if release.build == String(currentBuild) {
                phase = .current
                message = "当前已是最新正式版（\(release.version)，构建 \(release.build)）"
            } else if let serverBuild = Int(release.build), serverBuild > currentBuild {
                phase = .available
                message = "发现新版本 \(release.version)，构建 \(release.build)"
            } else {
                phase = .current
                message = "当前版本不低于服务器正式版，已阻止降级安装。"
            }
        } catch is CancellationError {
            phase = .idle
            message = "已取消检查。"
        } catch {
            phase = .failed
            message = error.localizedDescription
        }
    }

    func downloadAndInstall() async {
        guard !isBusy, let release, phase == .available else { return }
        let missing = TNBInstallEngine.shared.missingPrerequisites()
        guard missing.isEmpty else {
            phase = .failed
            message = TNBAppUpdate.UpdateError.prerequisites(missing).localizedDescription
            return
        }
        phase = .downloading
        progress = 0
        message = "正在下载并核对 SHA256…"
        var downloadedURL: URL?
        defer {
            if let downloadedURL { try? FileManager.default.removeItem(at: downloadedURL) }
        }
        do {
            let url = try await TNBAppUpdate.download(release) { value in
                Task { @MainActor in self.progress = value }
            }
            downloadedURL = url
            phase = .verifying
            progress = nil
            message = "下载完成，正在检查安装包结构…"
            try await TNBAppUpdate.validatePackage(at: url, release: release)
            phase = .installing
            message = "校验通过，正在签名并安装 TreeNB…"
            let presenter = Self.presentingViewController()
            let result = await TNBInstallEngine.shared.install(ipaURL: url, presentingViewController: presenter) { event in
                Task { @MainActor in
                    self.message = event.message
                    if let value = event.progress { self.progress = value }
                }
            }
            switch result {
            case .success:
                phase = .completed
                message = "更新安装请求已完成。请重新打开 TreeNB，并在本页确认构建号。"
            case .failure(let error):
                phase = .failed
                message = error.localizedDescription
            }
        } catch is CancellationError {
            phase = .available
            message = "已取消下载。"
        } catch {
            phase = .failed
            message = error.localizedDescription
        }
    }

    private static func presentingViewController() -> UIViewController? {
        let scene = UIApplication.shared.connectedScenes
            .first(where: { $0.activationState == .foregroundActive }) as? UIWindowScene
            ?? UIApplication.shared.connectedScenes.first as? UIWindowScene
        var root = scene?.windows.first(where: { $0.isKeyWindow })?.rootViewController
        while let presented = root?.presentedViewController { root = presented }
        return root
    }
}

private final class SecureRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        guard let url = request.url, url.scheme?.lowercased() == "https",
              url.host?.isEmpty == false, url.user == nil, url.password == nil else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }
}
