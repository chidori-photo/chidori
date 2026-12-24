import GRDB
import ChidoriDomain

/// Turns the rules of smart collections into one query for their items.
struct SmartCollectionQuery {
    let statement: (sql: String, arguments: StatementArguments) = ("SELECT 0", [])

    init(_ ordered: [SmartCollection]) {}
}
