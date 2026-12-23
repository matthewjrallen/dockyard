import Foundation

/// Public connection fields for a verified DDEV project. Passwords are read separately on request.
public struct LocalDatabaseConnection: Equatable, Sendable {
    public enum Engine: String, Equatable, Sendable {
        case mysql, mariadb, postgresql

        public var title: String {
            switch self {
            case .mysql: "MySQL"
            case .mariadb: "MariaDB"
            case .postgresql: "PostgreSQL"
            }
        }
    }

    public let engine: Engine
    public let port: Int
    public let database: String
    public let username: String
    public var host: String { "127.0.0.1" }

    public init(project: Project) throws {
        let db = project.databaseConnection
        let type = project.databaseType.lowercased()
        guard let engine = Engine(rawValue: type == "postgres" ? "postgresql" : type),
              let port = db["published_port"].flatMap(Int.init), (1...65535).contains(port),
              let database = db["dbname"], !database.isEmpty,
              let username = db["username"], !username.isEmpty,
              [database, username].allSatisfy({ !($0.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)) }) else {
            throw DockyardError("DDEV did not report a supported local database connection.",
                                detail: "Check the database engine and published port in the project’s DDEV configuration.")
        }
        self.engine = engine
        self.port = port
        self.database = database
        self.username = username
    }

    public func url(scheme: String) -> URL? {
        guard let segment = database.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/%"))) else {
            return nil
        }
        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        components.port = port
        components.user = username
        components.percentEncodedPath = "/" + segment
        return components.url
    }
}
