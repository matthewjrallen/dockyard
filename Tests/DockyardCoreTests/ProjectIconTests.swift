import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import DockyardCore

private struct IconFixture {
    let location = FileManager.default.temporaryDirectory.appending(path: "Dockyard Icon " + UUID().uuidString)
    var root: URL { location.appending(path: "Project #1") }
    var storage: URL { location.appending(path: "App Support") }

    func project(docroot: String = "custom public", type: String = "php") -> Project {
        Project(name: "Icon Fixture", root: root.resolvingSymlinksInPath(), type: type, status: .stopped,
                primaryURL: URL(string: "https://site.test"), documentRoot: docroot)
    }

    func write(_ contents: String, to path: String) throws {
        let url = root.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(contents.utf8).write(to: url)
    }

    @discardableResult func image(_ path: String, width: Int, height: Int? = nil, red: CGFloat = 0.25) throws -> URL {
        let url = root.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let size = height ?? width
        let context = try #require(CGContext(data: nil, width: width, height: size, bitsPerComponent: 8, bytesPerRow: width * 4,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: red, green: 0.2, blue: 0.1, alpha: 0.65)
        context.fill(CGRect(x: 0, y: 0, width: width, height: size))
        let image = try #require(context.makeImage())
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        return url
    }

    func dimensions(_ bytes: Data?) throws -> [Int] {
        let data = try #require(bytes)
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        return [image.width, image.height]
    }

    func clean() { try? FileManager.default.removeItem(at: location) }
}

@Test func touchIconUsesDocrootAndChoosesHigherResolutionSquare() async throws {
    let fixture = IconFixture()
    defer { fixture.clean() }
    try fixture.image("apple-touch-icon.png", width: 256)
    try fixture.image("custom public/apple-touch-icon.png", width: 120)
    try fixture.image("custom public/apple-touch-icon-180x180.png", width: 180)
    try fixture.image("custom public/apple-touch-icon-precomposed.png", width: 320, height: 240)
    let store = ProjectIconStore(directory: fixture.storage)
    let icon = await store.refresh(fixture.project())
    #expect(try fixture.dimensions(icon) == [180, 180])
}

@Test func touchIconHonoursHTMLWithoutFetchingRemoteOrFollowingSymlinks() async throws {
    let fixture = IconFixture()
    defer { fixture.clean() }
    try fixture.image("custom public/apple-touch-icon.png", width: 180)
    try fixture.image("custom public/images/site logo.png", width: 95)
    let outside = try fixture.image("outside.png", width: 280)
    try FileManager.default.moveItem(at: outside, to: fixture.location.appending(path: "outside.png"))
    try FileManager.default.createSymbolicLink(at: fixture.root.appending(path: "custom public/out.png"),
                                              withDestinationURL: fixture.location.appending(path: "outside.png"))
    try fixture.write("""
    <!-- <link rel="apple-touch-icon" href="/apple-touch-icon.png"> -->
    <link rel="apple-touch-icon" href="https://other.test/apple-touch-icon.png">
    <link rel="apple-touch-icon" href="/out.png">
    <link href='https://site.test/images/site%20logo.png?v=2' rel='apple-touch-icon-precomposed'>
    """, to: "custom public/index.html")
    let result = await ProjectIconStore(directory: fixture.storage).refresh(fixture.project())
    #expect(try fixture.dimensions(result) == [95, 95])
}

@Test func iconFallbackHandlesWordPressUploadsAndExcludesUnrelatedFiles() async throws {
    let fixture = IconFixture()
    defer { fixture.clean() }
    for directory in ["plugins", "vendor", "node_modules", "backups", ".git", "example"] {
        try fixture.image("custom public/\(directory)/apple-touch-icon.png", width: 250)
    }
    try fixture.write("invalid PNG", to: "custom public/apple-touch-icon.png")
    try fixture.image("custom public/favicon.png", width: 32)
    try fixture.image("custom public/wp-content/uploads/2026/12/site-icon.png", width: 145)
    try fixture.write("<link rel=icon href=/wp-content/uploads/2026/12/site-icon.png>", to: "custom public/index.htm")
    let store = ProjectIconStore(directory: fixture.storage)
    let icon = await store.refresh(fixture.project(type: "wordpress"))
    #expect(try fixture.dimensions(icon) == [145, 145])
    try FileManager.default.removeItem(at: fixture.root.appending(path: "custom public/index.htm"))
    let fallback = await store.refresh(fixture.project(type: "wordpress"), force: true)
    #expect(try fixture.dimensions(fallback) == [32, 32])
    try FileManager.default.removeItem(at: fixture.root.appending(path: "custom public/favicon.png"))
    #expect(await store.refresh(fixture.project(type: "wordpress"), force: true) == nil)
}

@Test func cachesIconsAndInvalidatesChangedSources() async throws {
    let fixture = IconFixture()
    defer { fixture.clean() }
    let project = fixture.project()
    let store = ProjectIconStore(directory: fixture.storage)
    let now = Date()
    try fixture.image("custom public/apple-touch-icon.png", width: 110)
    let original = await store.refresh(project, now: now)
    #expect(try fixture.dimensions(original) == [110, 110])
    let relaunched = ProjectIconStore(directory: fixture.storage)
    #expect(await relaunched.cached(project) == original)
    try fixture.image("custom public/apple-touch-icon-180x180.png", width: 180)
    #expect(await relaunched.refresh(project, now: now.addingTimeInterval(5)) == original)
    try fixture.image("custom public/apple-touch-icon.png", width: 175)
    let refreshed = await relaunched.refresh(project, now: now.addingTimeInterval(6))
    #expect(try fixture.dimensions(refreshed) == [180, 180])
}

@Test func managedCustomIconSurvivesMovingSourceAndCanBeReset() async throws {
    let fixture = IconFixture()
    defer { fixture.clean() }
    let project = fixture.project(docroot: "web")
    try fixture.image("web/apple-touch-icon.png", width: 180)
    let file = try fixture.image("custom.png", width: 75, height: 50)
    let store = ProjectIconStore(directory: fixture.storage)
    let selected = try await store.choose(file.resolvingSymlinksInPath(), for: project)
    #expect(try fixture.dimensions(selected) == [75, 50])
    try FileManager.default.removeItem(at: file)
    let relaunched = ProjectIconStore(directory: fixture.storage)
    #expect(await relaunched.refresh(project, force: true) == selected)
    try await relaunched.reset(project)
    let automatic = await relaunched.refresh(project)
    #expect(try fixture.dimensions(automatic) == [180, 180])
}
