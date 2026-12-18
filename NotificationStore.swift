import Foundation
import SQLite3

struct NotificationStore {
    struct Entry {
        let id: Int64
        let date: Double
        let text: String
    }

    enum ReadError: Error {
        case access
        case schema
        case query
    }

    let path: String

    static var system: Self {
        Self(path: FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Group Containers/group.com.apple.usernoted/db2/db").path)
    }

    func entries(since: Double) throws -> [Entry] {
        var db: OpaquePointer?
        let opened = sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil)
        defer { sqlite3_close(db) }
        guard opened == SQLITE_OK else { throw ReadError.access }

        var statement: OpaquePointer?
        let sql = """
            SELECT rec_id, delivered_date, data FROM record
            WHERE delivered_date >= ? ORDER BY delivered_date, rec_id
            """
        let prepared = sqlite3_prepare_v2(db, sql, -1, &statement, nil)
        defer { sqlite3_finalize(statement) }
        if prepared == SQLITE_ERROR { throw ReadError.schema }
        if prepared == SQLITE_AUTH || prepared == SQLITE_PERM || prepared == SQLITE_CANTOPEN {
            throw ReadError.access
        }
        guard prepared == SQLITE_OK,
              sqlite3_bind_double(statement, 1, since) == SQLITE_OK else { throw ReadError.query }

        var result: [Entry] = []
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_DONE:
                return result
            case SQLITE_ROW:
                guard let bytes = sqlite3_column_blob(statement, 2) else { continue }
                let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, 2)))
                guard let text = Self.notificationText(data) else { continue }
                result.append(Entry(id: sqlite3_column_int64(statement, 0),
                                    date: sqlite3_column_double(statement, 1), text: text))
            default:
                throw ReadError.query
            }
        }
    }

    static func notificationText(_ data: Data) -> String? {
        guard let plist = try? PropertyListSerialization.propertyList(from: data, format: nil),
              let root = plist as? [String: Any],
              let request = root["req"] as? [String: Any]
        else { return nil }
        let text = ["titl", "subt", "body"].compactMap { request[$0] as? String }.joined(separator: "\n")
        return text.isEmpty ? nil : text
    }
}
