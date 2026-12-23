import Foundation
import Testing
import DockyardCore

@Test func databaseLaunchUsesVerifiedLoopbackFieldsWithoutPassword() throws {
    let project = Project(name: "shop", root: URL(fileURLWithPath: "/tmp/example project"), type: "php",
                          status: .running, databaseType: "postgres", databaseConnection: [
        "host": "db", "published_port": "49231", "dbname": "shop/archive #1",
        "username": "local+db@example", "password": "must-never-be-forwarded"
    ])
    let connection = try LocalDatabaseConnection(project: project)
    let url = try #require(connection.url(scheme: "postgresql"))
    let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
    #expect(connection.engine == .postgresql)
    #expect(components.host == "127.0.0.1")
    #expect(components.port == 49231)
    #expect(components.user == "local+db@example")
    #expect(components.percentEncodedPath == "/shop%2Farchive%20%231")
    #expect(components.password == nil)
    #expect(!url.absoluteString.contains("must-never-be-forwarded"))
}

@Test func databaseLaunchRejectsMissingPortsAndUnsupportedDatabaseTypes() throws {
    var project = Project(name: "shop", root: URL(fileURLWithPath: "/tmp/example project"), type: "php",
                          status: .running, databaseType: "mariadb",
                          databaseConnection: ["published_port": "65536", "dbname": "db", "username": "db"])
    #expect(throws: DockyardError.self) { try LocalDatabaseConnection(project: project) }
    project.databaseConnection["published_port"] = "49231"
    project.databaseConnection["dbname"] = ""
    #expect(throws: DockyardError.self) { try LocalDatabaseConnection(project: project) }
    project.databaseConnection["dbname"] = "db"
    project.databaseType = "sqlite"
    #expect(throws: DockyardError.self) { try LocalDatabaseConnection(project: project) }
}
