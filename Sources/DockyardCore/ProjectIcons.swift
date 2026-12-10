import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

public actor ProjectIconStore {
    fileprivate struct Stamp: Codable, Equatable {
        let date: Date?
        let size: Int
        let inode: UInt64?

        init?(_ url: URL) {
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
                  attributes[.type] as? FileAttributeType == .typeRegular,
                  let size = attributes[.size] as? Int, (1...24_000_000).contains(size) else { return nil }
            self.date = attributes[.modificationDate] as? Date
            self.size = size
            self.inode = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value
        }
    }

    private struct Cache: Codable {
        let checked: Date
        let documentRoot: String
        let checkedWordPressMetadata: Bool
        let source: URL?
        let stamp: Stamp?
        let thumbnail: Data?
    }

    private let directory: URL
    private var cache: [String: Cache] = [:]
    private var custom: [String: Data] = [:]

    public init(directory: URL) { self.directory = directory }

    public func cached(_ project: Project) -> Data? {
        customThumbnail(project) ?? entry(project)?.thumbnail
    }

    public func refresh(_ project: Project, ddev: DDEV? = nil, force: Bool = false, now: Date = .now) async -> Data? {
        if let image = customThumbnail(project) { return image }
        let scan = IconDiscovery(project)
        let canQueryWordPress = ddev != nil && project.status == .running && project.isWordPress
        if let old = entry(project), !force, old.documentRoot == project.documentRoot,
           (!canQueryWordPress || old.checkedWordPressMetadata),
           now.timeIntervalSince(old.checked) < 600,
           old.source.flatMap({ scan.safe($0) }).flatMap(Stamp.init) == old.stamp {
            return old.thumbnail
        }

        var icon: IconDiscovery.Icon?
        var checkedWordPressMetadata = false
        if canQueryWordPress, let ddev,
           let metadata = try? await WordPress(ddev: ddev).iconMetadata(project) {
            checkedWordPressMetadata = true
            icon = scan.wordPressIcon(files: metadata.files, url: metadata.url) ?? scan.themeIcon(directories: metadata.themeDirectories)
        }
        if Task.isCancelled { return cached(project) }
        icon = icon ?? scan.touchIcon() ?? scan.favicon()
        if let image = customThumbnail(project) { return image }
        let updated = Cache(checked: now, documentRoot: project.documentRoot, checkedWordPressMetadata: checkedWordPressMetadata,
                            source: icon?.url, stamp: icon.flatMap { Stamp($0.url) }, thumbnail: icon?.thumbnail)
        cache[project.id] = updated
        if let data = try? JSONEncoder().encode(updated) { try? save(data, at: location(project, "json")) }
        return updated.thumbnail
    }

    public func choose(_ file: URL, for project: Project) throws -> Data {
        guard let stamp = Stamp(file), let bytes = try? Data(contentsOf: file, options: .mappedIfSafe),
              bytes.count == stamp.size, let image = IconDiscovery.thumbnail(
                CGImageSourceCreateWithData(bytes as CFData, nil))?.data else {
            throw DockyardError("This image could not be used.", detail: "Choose a supported image file up to 24 MB.")
        }
        try save(bytes, at: location(project, "image"))
        custom[project.id] = image
        return image
    }

    public func reset(_ project: Project) throws {
        let file = location(project, "image")
        if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
        custom.removeValue(forKey: project.id)
    }

    private func location(_ project: Project, _ suffix: String) -> URL {
        let hash = SHA256.hash(data: Data(project.id.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appending(path: hash + "." + suffix)
    }

    private func customThumbnail(_ project: Project) -> Data? {
        if let image = custom[project.id] { return image }
        let path = location(project, "image")
        guard Stamp(path) != nil, let image = IconDiscovery.thumbnail(CGImageSourceCreateWithURL(path as CFURL, nil))?.data else { return nil }
        custom[project.id] = image
        return image
    }

    private func entry(_ project: Project) -> Cache? {
        if let saved = cache[project.id] { return saved }
        let file = location(project, "json")
        guard let data = try? Data(contentsOf: file),
              let saved = try? JSONDecoder().decode(Cache.self, from: data) else { return nil }
        cache[project.id] = saved
        return saved
    }

    private func save(_ data: Data, at path: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: path, options: .atomic)
    }
}

private struct IconDiscovery {
    private typealias Stamp = ProjectIconStore.Stamp

    struct Icon {
        let url: URL
        let thumbnail: Data
        let rank: Int
        let square: Bool
        let resolution: Int

        var priority: [Int] { [rank, square ? 0 : 1, -resolution] }
    }

    private static let excluded: Set<String> = [
        "node_modules", "vendor", "backup", "backups", "cache", "caches", "plugins", "mu-plugins",
        "examples", "example", "samples", "test", "tests", "fixtures", "bower_components", "wp-admin", "wp-includes"
    ]
    private static let assets = ["assets", "images", "img", "icons", "static", "media", "assets/images", "assets/icons"]
    private static let touch = try! NSRegularExpression(pattern: #"^apple-touch-icon(?:[-_][a-z0-9]+)*\.(png|ico|jpe?g|webp|gif|avif|heic)$"#)
    private static let link = try! NSRegularExpression(pattern: #"(?is)<!--.*?-->|<link\b(?:"[^"]*"|'[^']*'|[^'">])*>"#)
    private static let attribute = try! NSRegularExpression(pattern: #"(?i)\s+(rel|href)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))"#)
    private static let resourceKeys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey]

    let project: Project
    let root: URL
    let document: URL

    init(_ project: Project) {
        self.project = project
        root = project.root.standardizedFileURL.resolvingSymlinksInPath()
        let proposed = root.appending(path: project.documentRoot, directoryHint: .isDirectory).standardizedFileURL
        let resolved = proposed.resolvingSymlinksInPath()
        document = Self.contains(resolved, in: root) && proposed.path == resolved.path ? resolved : root
    }

    private static func contains(_ url: URL, in root: URL) -> Bool {
        url.path == root.path || url.path.hasPrefix(root.path + "/")
    }

    func safe(_ url: URL) -> URL? {
        let candidate = url.standardizedFileURL
        guard Self.contains(candidate, in: root),
              candidate.path == candidate.resolvingSymlinksInPath().path,
              candidate.pathComponents.dropFirst(root.pathComponents.count).allSatisfy({
                  !$0.hasPrefix(".") && !Self.excluded.contains($0.lowercased())
              }) else { return nil }
        return candidate
    }

    func touchIcon() -> Icon? {
        let pages = documents()
        let linked = links(from: pages, matching: ["apple-touch-icon", "apple-touch-icon-precomposed"])
        if let icon = best(linked.map { ($0, 0) }) { return icon }
        let bases = document.path == root.path ? [document] : [document, root]
        for (index, base) in bases.enumerated() {
            if let icon = best(scan(base, depth: 0, budget: 400, where: isTouch).map({ ($0, index + 1) })) { return icon }
        }
        let assets = bases.flatMap { base in
            Self.assets.flatMap { scan(base.appending(path: $0), depth: 2, budget: 150, where: isTouch) }
        }
        if let icon = best(assets.map { ($0, 3) }) { return icon }

        let content = [document.appending(path: "wp-content"), document.appending(path: "app"), root.appending(path: "wp-content")]
        let uploads = content.flatMap { scan($0.appending(path: "uploads"), depth: 4, budget: 600, where: isTouch) }
        if let icon = best(uploads.map { ($0, 5) }) { return icon }
        return best(bases.flatMap { scan($0, depth: 5, budget: 1_600, where: isTouch) }.map { ($0, 6) })
    }

    func themeIcon(directories: [String]) -> Icon? {
        for directory in directories where !directory.isEmpty && !directory.hasPrefix("/") && !directory.split(separator: "/").contains("..") {
            let candidates = scan(root.appending(path: directory), depth: 3, budget: 300) { isTouch($0) || isFavicon($0) }
            if let icon = best(candidates.map({ ($0, isTouch($0.lastPathComponent.lowercased()) ? 0 : 1) })) { return icon }
        }
        return nil
    }

    func wordPressIcon(files: [String], url: String?) -> Icon? {
        let candidates = files.filter { !$0.hasPrefix("/") && !$0.split(separator: "/").contains("..") }
            .map { root.appending(path: $0) }
        if let icon = best(candidates.map { ($0, 0) }) { return icon }
        guard let url, let file = localLink(url, from: document.appending(path: "index.php")) else { return nil }
        return best([(file, 0)])
    }

    func favicon() -> Icon? {
        let linked = links(from: documents(), matching: ["icon"])
        if project.isWordPress,
           let icon = best(linked.filter {
               $0.path.contains("/wp-content/uploads/") || $0.path.contains("/app/uploads/")
           }.map { ($0, 0) }) { return icon }
        if let icon = best(linked.map { ($0, 1) }) { return icon }
        let locations = [document, root] + Self.assets.map { document.appending(path: $0) }
        return best(locations.enumerated().flatMap { rank, path in
            scan(path, depth: 0, budget: 400, where: isFavicon).map { ($0, rank + 2) }
        })
    }

    private func isTouch(_ name: String) -> Bool {
        Self.touch.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) != nil
    }

    private func isFavicon(_ name: String) -> Bool {
        name.hasPrefix("favicon.") || name.hasPrefix("favicon-")
    }

    private func documents() -> [URL] {
        let homepage = ["index.html", "index.htm", "default.html", "home.html"].flatMap { name in
            [document.appending(path: name), root.appending(path: name)]
        }
        let other = scan(document, depth: 1, budget: 350) { $0.hasSuffix(".html") || $0.hasSuffix(".htm") }
        var seen = Set<URL>()
        return Array((homepage + other).filter { seen.insert($0).inserted && safe($0).flatMap(Stamp.init) != nil }.prefix(16))
    }

    private func links(from pages: [URL], matching types: Set<String>) -> [URL] {
        for page in pages {
            guard let reader = try? FileHandle(forReadingFrom: page),
                  let bytes = try? reader.read(upToCount: 512_000) else { continue }
            let html = String(decoding: bytes, as: UTF8.self)
            let candidates = Self.link.matches(in: html, range: NSRange(html.startIndex..., in: html)).compactMap { match -> URL? in
                let tag = String((html as NSString).substring(with: match.range))
                guard !tag.hasPrefix("<!--") else { return nil }
                var attributes: [String: String] = [:]
                for field in Self.attribute.matches(in: tag, range: NSRange(tag.startIndex..., in: tag)) {
                    let key = (tag as NSString).substring(with: field.range(at: 1)).lowercased()
                    if let capture = (2...4).map({ field.range(at: $0) }).first(where: { $0.location != NSNotFound }) {
                        attributes[key] = (tag as NSString).substring(with: capture)
                    }
                }
                let relations = (attributes["rel"] ?? "").lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
                guard !types.isDisjoint(with: relations), let href = attributes["href"] else { return nil }
                return localLink(href, from: page)
            }
            let valid = candidates.filter { safe($0).flatMap(Stamp.init) != nil }
            if !valid.isEmpty, best(valid.map { ($0, 0) }) != nil { return valid }
        }
        return []
    }

    private func localLink(_ href: String, from page: URL) -> URL? {
        guard let link = URLComponents(string: href.trimmingCharacters(in: .whitespacesAndNewlines)),
              !link.path.isEmpty, link.user == nil, link.password == nil,
              link.scheme == nil || ["https", "http"].contains(link.scheme?.lowercased() ?? "") else { return nil }
        if let host = link.host {
            let hosts = project.hostnames + [project.primaryURL?.host].compactMap { $0 }
            guard hosts.contains(where: { $0.caseInsensitiveCompare(host) == .orderedSame }) else { return nil }
        } else if link.scheme != nil { return nil }
        let base = link.path.hasPrefix("/") || link.host != nil ? document : page.deletingLastPathComponent()
        return safe(base.appending(path: link.path))
    }

    private func scan(_ directory: URL, depth: Int, budget: Int, where matches: (String) -> Bool) -> [URL] {
        guard let path = safe(directory), let entries = FileManager.default.enumerator(
            at: path, includingPropertiesForKeys: Array(Self.resourceKeys), options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else { return [] }
        var candidates: [URL] = []
        for case let file as URL in entries.prefix(budget) {
            guard let info = try? file.resourceValues(forKeys: Self.resourceKeys) else { continue }
            let name = file.lastPathComponent.lowercased()
            if info.isSymbolicLink == true || Self.excluded.contains(name)
                || (info.isDirectory == true && (entries.level > depth || name == "themes")) {
                entries.skipDescendants()
            } else if info.isRegularFile == true && matches(name) {
                candidates.append(file)
                if candidates.count == 80 { break }
            }
        }
        return candidates.sorted { $0.path < $1.path }
    }

    private func best(_ candidates: [(URL, Int)]) -> Icon? {
        var seen = Set<URL>()
        return candidates.compactMap { url, rank -> Icon? in
            guard let file = safe(url), seen.insert(file).inserted, Stamp(file) != nil,
                  let thumb = Self.thumbnail(CGImageSourceCreateWithURL(file as CFURL, nil)) else { return nil }
            return Icon(url: file, thumbnail: thumb.data, rank: rank, square: thumb.square, resolution: thumb.resolution)
        }.min { $0.priority.lexicographicallyPrecedes($1.priority) }
    }

    static func thumbnail(_ source: CGImageSource?) -> (data: Data, square: Bool, resolution: Int)? {
        guard let source, CGImageSourceGetStatus(source) == .statusComplete else { return nil }
        let count = min(CGImageSourceGetCount(source), 16)
        let images = (0..<count).compactMap { index -> (index: Int, width: Int, height: Int)? in
            guard let info = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
                  let width = info[kCGImagePropertyPixelWidth] as? Int, let height = info[kCGImagePropertyPixelHeight] as? Int,
                  (1...8192).contains(width), (1...8192).contains(height), width * height <= 24_000_000 else { return nil }
            return (index, width, height)
        }
        let ranked = images.sorted { min($0.width, $0.height) > min($1.width, $1.height) }
        for image in ranked {
            guard let preview = CGImageSourceCreateThumbnailAtIndex(source, image.index, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 192, kCGImageSourceShouldCacheImmediately: true
            ] as CFDictionary) else { continue }
            let bytes = NSMutableData()
            guard let output = CGImageDestinationCreateWithData(bytes, UTType.png.identifier as CFString, 1, nil) else { continue }
            CGImageDestinationAddImage(output, preview, nil)
            if CGImageDestinationFinalize(output) {
                return (bytes as Data, image.width == image.height, min(image.width, image.height))
            }
        }
        return nil
    }
}
