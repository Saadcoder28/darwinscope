import Darwin
import SQLite3

public enum StoreError: Error, Sendable, Hashable {
    /// The database was written by a newer version of DarwinScope.
    case newerSchema(version: Int)
    /// The file is a database of another program.
    case notAHistory
    case cannotOpenFile(errno: Int32)
    case sqlite(code: Int32, message: String)
}

/// A minimal wrapper over the system SQLite. Not Sendable: one owner, the store actor.
final class Database {
    enum Value {
        case integer(Int)
        case real(Double)
        case text(String)
        case null
    }

    struct Row {
        fileprivate let statement: OpaquePointer
        func integer(_ column: Int32) -> Int { Int(sqlite3_column_int64(statement, column)) }
        func real(_ column: Int32) -> Double { sqlite3_column_double(statement, column) }
        func text(_ column: Int32) -> String? { sqlite3_column_text(statement, column).map { String(cString: $0) } }
    }

    private let handle: OpaquePointer
    private var statements: [String: OpaquePointer] = [:]

    init(path: String) throws {
        // Created here so that only the owner can ever read it, and tightened if the file already
        // existed; SQLite gives its -wal and -shm files the same permissions.
        let descriptor = open(path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw StoreError.cannotOpenFile(errno: errno) }
        defer { close(descriptor) }
        guard fchmod(descriptor, 0o600) == 0 else { throw StoreError.cannotOpenFile(errno: errno) }

        var opened: OpaquePointer?
        let code = sqlite3_open_v2(path, &opened, SQLITE_OPEN_READWRITE | SQLITE_OPEN_NOMUTEX, nil)
        guard code == SQLITE_OK, let opened else {
            let message = opened.map { String(cString: sqlite3_errmsg($0)) } ?? "out of memory"
            sqlite3_close(opened)
            throw StoreError.sqlite(code: code, message: message)
        }
        handle = opened
        sqlite3_busy_timeout(handle, 1000)
    }

    deinit {
        for statement in statements.values { sqlite3_finalize(statement) }
        sqlite3_close(handle)
    }

    /// Runs SQL without parameters; may hold several statements.
    func execute(_ sql: String) throws {
        try check(sqlite3_exec(handle, sql, nil, nil, nil))
    }

    /// Runs one statement, keeping it prepared for next time.
    @discardableResult
    func run<T>(_ sql: String, _ values: [Value] = [], row: (Row) -> T) throws -> [T] {
        let statement = try prepare(sql)
        defer {
            sqlite3_reset(statement)
            sqlite3_clear_bindings(statement)
        }
        for (index, value) in values.enumerated() {
            let position = Int32(index + 1)
            switch value {
            case .integer(let integer): try check(sqlite3_bind_int64(statement, position, Int64(integer)))
            case .real(let real): try check(sqlite3_bind_double(statement, position, real))
            case .text(let text):
                // SQLITE_TRANSIENT, a C cast that Swift does not import: SQLite copies the text.
                let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
                try check(sqlite3_bind_text(statement, position, text, -1, transient))
            case .null: try check(sqlite3_bind_null(statement, position))
            }
        }
        var results: [T] = []
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: results.append(row(Row(statement: statement)))
            case SQLITE_DONE: return results
            case let code: try check(code)
            }
        }
    }

    func run(_ sql: String, _ values: [Value] = []) throws {
        try run(sql, values) { _ in }
    }

    func transaction(_ body: () throws -> Void) throws {
        try execute("BEGIN IMMEDIATE")
        do {
            try body()
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    private func prepare(_ sql: String) throws -> OpaquePointer {
        if let statement = statements[sql] { return statement }
        var statement: OpaquePointer?
        try check(sqlite3_prepare_v2(handle, sql, -1, &statement, nil))
        guard let statement else { throw StoreError.sqlite(code: SQLITE_MISUSE, message: "empty statement") }
        statements[sql] = statement
        return statement
    }

    private func check(_ code: Int32) throws {
        guard code == SQLITE_OK else {
            throw StoreError.sqlite(code: code, message: String(cString: sqlite3_errmsg(handle)))
        }
    }
}
