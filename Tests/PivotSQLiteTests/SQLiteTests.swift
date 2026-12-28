// SPDX-License-Identifier: Apache-2.0
#if SQLite
import JSON
import Pivot
import PivotSQLite
import SQLiteSwift
import Testing

@Suite("SQLite")
struct SQLiteTests {
    @Test func groupsInTheDatabase() async throws {
        let database = try await database(orders)
        let result = try #require(try await compare("""
            {"version": 1, "filter": [{"column": "amount", "op": "less", "value": 40}], "groupBy": ["region"],
             "measures": [{"as": "total", "op": "sum", "column": "amount"}, {"as": "channels", "op": "count-distinct", "column": "channel"}]}
            """, columns: [.init("amount", unit: "EUR", isAdditive: true)], in: database))
        #expect(result.rowsRead == 2)
        #expect(result.table.filteredRows == 1)
        #expect(result.table[1, "total"] == .number(try JSONNumber(parsing: "0.3")))
        #expect(try await result.keys(ofRow: 0, in: database) == [1, 2, 3])
    }

    /// The same channel in two gathered regions is one channel of the others.
    @Test func countsDistinctValuesOfTheOthers() async throws {
        let database = try await database(orders + "INSERT INTO orders VALUES ('East', 'Direct', '2026-03-01', 1), ('West', 'Direct', '2026-03-02', 2);")
        let channels = PivotDefinition.Measure("channels", .countDistinct, of: "channel"), total = PivotDefinition.Measure("total", .sum, of: "amount")
        let others = try await compare(.init(groupBy: ["region"], measures: [channels, total], top: .init(1, of: "region", by: "total", others: "others")),
                                       "orders", in: database)
        #expect(others?.table[1, "channels"] == 2)
        try await compare(.init(groupBy: ["region", "date"], measures: [channels], top: .init(1, of: "region", by: "channels")), "orders", in: database)
    }

    @Test func gathersTheTimesOfADay() async throws {
        let database = try await database("""
            CREATE TABLE visits (at TEXT);
            WITH RECURSIVE minutes(n) AS (SELECT 0 UNION ALL SELECT n + 1 FROM minutes WHERE n < 2879)
            INSERT INTO visits SELECT strftime('%Y-%m-%dT%H:%M:%SZ', '2026-01-31', n || ' minutes') FROM minutes;
            """)
        let count = PivotDefinition.Measure("count", .count)
        let months = try await compare(.init(derive: [.init("month", from: "at", .datePart(.month))], groupBy: ["month"], measures: [count]),
                                       "visits", in: database)
        #expect(months?.rowsRead == 2)
        let hours = try await compare(.init(derive: [.init("hour", from: "at", .datePart(.hour))], groupBy: ["hour"], measures: [count]),
                                      "visits", in: database)
        #expect(hours?.rowsRead == 48)
    }

    /// Without the way back by pages this would list a thousand combinations.
    @Test func findsTheRowsOfManyValues() async throws {
        let database = try await database("""
            CREATE TABLE samples (line TEXT, value);
            WITH RECURSIVE numbers(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM numbers WHERE n < 3000)
            INSERT INTO samples SELECT iif(n % 3, 'a', 'b'), iif(n % 2, n % 1000, (n % 1000) * 1.0) FROM numbers;
            """)
        let result = try await compare(.init(filter: [.init("value", .isGreater(3))], groupBy: ["line"],
                                             measures: [.init("median", .median, of: "value")]), "samples", in: database)
        #expect(result?.rowsRead == 1_992)
    }

    @Test func sumsBeyondTheDatabasesIntegers() async throws {
        let database = try await database("""
            CREATE TABLE sizes (bytes INTEGER);
            INSERT INTO sizes VALUES (9223372036854775807), (9223372036854775807), (1);
            """)
        let result = try await compare(.init(measures: [.init("total", .sum, of: "bytes")]), "sizes", in: database)
        #expect(result?.table[0, "total"] == .number(try JSONNumber(parsing: "18446744073709551615")))
    }

    /// 2^60 is written 1152921504606846976 as an integer and 1152921504606847000
    /// as a `Double`. SQLite finds the two equal, as decimals they aren't.
    @Test func tellsLargeNumbersApart() async throws {
        let database = try await database("""
            CREATE TABLE ids (id);
            INSERT INTO ids VALUES (1152921504606846976), (1.152921504606846976e18), (1152921504606846980);
            """)
        let result = try await compare(.init(measures: [.init("ids", .countDistinct, of: "id"), .init("last", .max, of: "id")]), "ids", in: database)
        #expect(result?.table.rows[0].values == [3, .number(try JSONNumber(parsing: "1152921504606847000"))])
        try await compare(.init(groupBy: ["id"], measures: [.init("count", .count)]), "ids", in: database)
        let id = try JSON.number(parsing: "1152921504606846976")
        try await compare(.init(filter: [.init("id", .isAtMost(id))], select: ["id"]), "ids", in: database)
    }

    @Test func readsAViewByItsKey() async throws {
        let database = try await database(orders + """
            CREATE TABLE managers (region TEXT, name TEXT);
            INSERT INTO managers VALUES ('North', 'Ada'), ('South', 'Grace');
            CREATE VIEW managed AS SELECT o.rowid AS id, m.name, o.amount FROM orders o JOIN managers m USING (region);
            """)
        let definition = PivotDefinition(groupBy: ["name"], measures: [.init("total", .sum, of: "amount")])
        let result = try await definition.evaluate(SQLitePivotSource(table: "managed", key: "id"), in: database)
        #expect(result.table.rows.map(\.values) == [["Ada", .number(try JSONNumber(parsing: "67"))], ["Grace", .number(try JSONNumber(parsing: "48.8"))]])
        #expect(try await result.keys(ofRow: 1, in: database) == [4, 5, 6])
        try await expectFailure(.contradiction, at: "key", definition, .init(table: "managed"), in: database)
        try await expectFailure(.contradiction, at: "key", definition, .init(table: "managed", key: "name"), in: database)
        try await expectFailure(.unknownColumn, at: "key", definition, .init(table: "managed", key: "rowid"), in: database)
    }

    @Test func quotesNames() async throws {
        let database = try await database(#"""
            CREATE TABLE "odd ""table""; --" ("a ""b""" TEXT, "rowid" INTEGER, "select" REAL);
            INSERT INTO "odd ""table""; --" VALUES ('x', 7, 0.5), ('x', 8, 0.25);
            """#)
        let definition = PivotDefinition(filter: [.init("a \"b\"", .isEqual("x"))], groupBy: ["a \"b\""],
                                         measures: [.init("total", .sum, of: "select"), .init("least", .min, of: "rowid")])
        let result = try await definition.evaluate(SQLitePivotSource(table: "odd \"table\"; --"), in: database)
        #expect(result.table.rows.map(\.values) == [["x", .number(try JSONNumber(parsing: "0.75")), 7]])
        #expect(try await result.keys(ofRow: 0, in: database) == [1, 2])
    }

    /// In UTF-16 SQLite orders texts by their bytes, which isn't the order of their characters.
    @Test func ordersTextsOfAnyEncoding() async throws {
        let database = try await database("""
            PRAGMA encoding = 'UTF-16le';
            CREATE TABLE words (word TEXT);
            INSERT INTO words VALUES ('ā'), ('b'), ('ÿ'), ('a');
            """)
        let measures = [PivotDefinition.Measure("first", .min, of: "word"), .init("last", .max, of: "word")]
        let result = try await compare(.init(measures: measures), "words", in: database)
        #expect(result?.table.rows[0].values == ["a", "ā"])
        try await compare(.init(filter: [.init("word", .isGreater("b"))], select: ["word"]), "words", in: database)
    }

    @Test func findsTextsInTheDatabase() async throws {
        let database = try await database("""
            CREATE TABLE t (a TEXT, b);
            INSERT INTO t VALUES ('North-East', 'Süd'), ('NORTH', 'SÜD'), ('South', 5), (NULL, NULL), ('100 %', '');
            """)
        func rowsRead(_ column: String, _ test: PivotDefinition.Condition.Test) async throws -> Int? {
            try await compare(.init(filter: [.init(column, test)], measures: [.init("n", .count)]), "t", in: database)?.rowsRead
        }
        // One row leaves the database if it did the test itself.
        #expect(try await rowsRead("a", .contains("North")) == 1)
        #expect(try await rowsRead("a", .contains("nORTH", ignoresCase: true)) == 1)
        #expect(try await rowsRead("a", .contains("%")) == 1)
        // The number in the column is an error in both.
        #expect(try await rowsRead("b", .contains("ü")) == nil)
        try await database.write { transaction throws(SQLiteError) in try transaction.executeScript("DELETE FROM t WHERE b = 5;") }
        #expect(try await rowsRead("b", .contains("ü")) == 1)
        #expect(try #require(await rowsRead("b", .contains("ü", ignoresCase: true))) > 1)
    }

    @Test func refusesWhatIsNotJSON() async throws {
        let database = try await database("""
            CREATE TABLE files (name TEXT, body, size REAL);
            INSERT INTO files VALUES ('a', 'text', 1), ('b', x'00ff', 9e999), (CAST(x'ff' AS TEXT), 'text', 2);
            """)
        let source = SQLitePivotSource(table: "files")
        try await expectFailure(.wrongType, at: "rows", .init(groupBy: ["body"]), source, in: database, row: 2)
        try await expectFailure(.wrongType, at: "rows", .init(measures: [.init("last", .max, of: "body")]), source, in: database, row: 2)
        try await expectFailure(.wrongType, at: "rows", .init(measures: [.init("total", .sum, of: "size")]), source, in: database, row: 2)
        try await expectFailure(.wrongType, at: "rows", .init(select: ["name"]), source, in: database, row: 3)
        // The value isn't needed to count it.
        let count = try await PivotDefinition(measures: [.init("bodies", .count, of: "body")]).evaluate(source, in: database)
        #expect(count.table[0, "bodies"] == 3)
    }

    @Test func namesMistakes() async throws {
        let database = try await database(orders + "INSERT INTO orders VALUES ('South', 'Direct', '2026-03-01', 'free');")
        let source = SQLitePivotSource(table: "orders"), count = PivotDefinition.Measure("count", .count)
        try await expectFailure(.unknownColumn, at: "table", .init(measures: [count]), .init(table: "nothing"), in: database)
        try await expectFailure(.unknownColumn, at: "groupBy[0]", .init(groupBy: ["Region"]), source, in: database)
        try await expectFailure(.unknownColumn, at: "columns", .init(measures: [count]),
                                .init(table: "orders", columns: [.init("price")]), in: database)
        // The row is the one of the text.
        try await expectFailure(.wrongType, at: "measures[0]", .init(measures: [.init("total", .sum, of: "amount")]), source, in: database, row: 7)
        try await expectFailure(.wrongType, at: "filter[0]", .init(filter: [.init("amount", .isLess(3))], measures: [count]),
                                source, in: database, row: 7)
    }

    @Test func boundsTheRowsThatLeaveTheDatabase() async throws {
        let database = try await database(orders)
        let source = SQLitePivotSource(table: "orders"), limits = PivotLimits(sourceRows: 4)
        let total = PivotDefinition.Measure("total", .sum, of: "amount")
        let grouped = try await PivotDefinition(groupBy: ["region", "channel"], measures: [total]).evaluate(source, in: database, limits: limits)
        #expect(grouped.table.rows.count == 4)
        try await expectFailure(.limitExceeded, at: "rows", .init(select: ["region"]), source, in: database, limits: limits)
        try await expectFailure(.limitExceeded, at: "rows", .init(groupBy: ["date"], measures: [total]), source, in: database, limits: limits)
    }

    @Test func passesOnTheDatabasesErrors() async throws {
        let database = try await database(orders)
        await database.close()
        await #expect(throws: SQLiteError.self) {
            try await PivotDefinition(groupBy: ["region"]).evaluate(SQLitePivotSource(table: "orders"), in: database)
        }
    }
}
#endif
