import Foundation

struct InstallCandidate: Identifiable, Equatable {
    var id: String { downloadURL.absoluteString }
    var filename: String
    var size: Int64?
    var sourceLabel: String
    var downloadURL: URL
}

/// Resolves a GitHub repository link to downloadable APK candidates.
/// No token is used (v1); responses are cached for 10 minutes with ETag revalidation.
final class GitHubResolver {
    private struct CacheEntry {
        var etag: String?
        var data: Data
        var date: Date
    }

    private var cache: [String: CacheEntry] = [:]
    private let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    func resolve(owner: String, repo: String, tag: String?, branch: String?) async throws -> [InstallCandidate] {
        // 1) Release assets (latest or the requested tag), unless a branch was given.
        if branch == nil {
            let releasePath = tag.map { "repos/\(owner)/\(repo)/releases/tags/\($0)" }
                ?? "repos/\(owner)/\(repo)/releases/latest"
            if let data = try? await api(releasePath),
               let candidates = Self.candidates(fromRelease: data, owner: owner, repo: repo),
               !candidates.isEmpty {
                return candidates
            }
        }
        // 2) Repository file tree on the requested or default branch.
        var effectiveBranch = branch
        if effectiveBranch == nil {
            let data = try await api("repos/\(owner)/\(repo)")
            effectiveBranch = Self.defaultBranch(fromRepo: data) ?? "main"
        }
        let branchName = effectiveBranch ?? "main"
        let encodedBranch = branchName.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? branchName
        let treeData = try await api("repos/\(owner)/\(repo)/git/trees/\(encodedBranch)?recursive=1")
        let (candidates, truncated) = Self.candidates(fromTree: treeData, owner: owner, repo: repo, branch: branchName)
        if candidates.isEmpty {
            throw truncated ? InstallCoreError.truncatedTree : InstallCoreError.noCandidates
        }
        return candidates
    }

    // MARK: Parsing (internal for tests)

    static func candidates(fromRelease data: Data, owner: String, repo: String) -> [InstallCandidate]? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let assets = object["assets"] as? [[String: Any]] else { return nil }
        let tag = object["tag_name"] as? String ?? ""
        return assets.compactMap { asset in
            guard let name = asset["name"] as? String, name.lowercased().hasSuffix(".apk"),
                  let urlString = asset["browser_download_url"] as? String,
                  let url = URL(string: urlString), url.scheme == "https" else { return nil }
            let size = (asset["size"] as? NSNumber)?.int64Value
            return InstallCandidate(filename: name, size: size,
                                    sourceLabel: "\(owner)/\(repo) \(tag)".trimmingCharacters(in: .whitespaces),
                                    downloadURL: url)
        }
    }

    static func defaultBranch(fromRepo data: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return object["default_branch"] as? String
    }

    static func candidates(fromTree data: Data, owner: String, repo: String, branch: String)
        -> (candidates: [InstallCandidate], truncated: Bool) {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tree = object["tree"] as? [[String: Any]] else { return ([], false) }
        let truncated = object["truncated"] as? Bool ?? false
        let candidates: [InstallCandidate] = tree.compactMap { entry in
            guard entry["type"] as? String == "blob",
                  let path = entry["path"] as? String, path.lowercased().hasSuffix(".apk") else { return nil }
            let encodedPath = path.split(separator: "/").map {
                String($0).addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String($0)
            }.joined(separator: "/")
            let encodedBranch = branch.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? branch
            guard let url = URL(string: "https://raw.githubusercontent.com/\(owner)/\(repo)/\(encodedBranch)/\(encodedPath)")
            else { return nil }
            let size = (entry["size"] as? NSNumber)?.int64Value
            return InstallCandidate(filename: (path as NSString).lastPathComponent, size: size,
                                    sourceLabel: "\(owner)/\(repo) @ \(branch)", downloadURL: url)
        }
        return (candidates, truncated)
    }

    // MARK: API

    private func api(_ path: String) async throws -> Data {
        let urlString = "https://api.github.com/\(path)"
        guard let url = URL(string: urlString) else { throw InstallCoreError.invalidURL }
        if let entry = cache[urlString], Date().timeIntervalSince(entry.date) < 600 {
            return entry.data
        }
        var request = URLRequest(url: url)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("HavalConnect/0.3.0", forHTTPHeaderField: "User-Agent")
        if let etag = cache[urlString]?.etag {
            request.setValue(etag, forHTTPHeaderField: "If-None-Match")
        }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw InstallCoreError.invalidURL }
        if http.statusCode == 304, let entry = cache[urlString] {
            cache[urlString] = CacheEntry(etag: entry.etag, data: entry.data, date: Date())
            return entry.data
        }
        if http.statusCode == 403 || http.statusCode == 429 {
            var reset: Date? = nil
            if let value = http.value(forHTTPHeaderField: "X-RateLimit-Reset"),
               let seconds = TimeInterval(value) {
                reset = Date(timeIntervalSince1970: seconds)
            }
            throw InstallCoreError.rateLimited(reset: reset)
        }
        guard http.statusCode == 200 else { throw InstallCoreError.httpStatus(http.statusCode) }
        cache[urlString] = CacheEntry(etag: http.value(forHTTPHeaderField: "ETag"), data: data, date: Date())
        return data
    }
}
