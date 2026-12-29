// SPDX-License-Identifier: Apache-2.0
#if Columnar
import Columnar
import JSON
import Pivot
import PivotColumnar
import Testing

@Suite("DuckDB")
struct ColumnarTests {
    typealias Measure = PivotDefinition.Measure

    private func number(_ text: String) throws -> JSON { try .number(parsing: text) }

    /// Runs statements in an engine without files.
    private func engine(_ statements: String...) async throws -> ColumnarEngine {
        let engine = try ColumnarEngine()
        for statement in statements { try await engine.query(statement) }
        return engine
    }

    @Test func groupsInTheDatabase() async throws {
        try await withEngine { engine, folder in
            let definition = try PivotDefinition(json: JSON.parse("""
                {"version": 1, "filter": [{"column": "amount", "op": "less", "value": 40}], "groupBy": ["region"],
                 "measures": [{"as": "total", "op": "sum", "column": "amount"}, {"as": "channels", "op": "count-distinct", "column": "channel"}]}
                """))
            for var source in try await orders.write(as: "orders", in: engine, folder: folder) {
                source.columns = [.init("amount", unit: "EUR", isAdditive: true)]
                let result = try #require(try await compare(definition, source, orders.objects(), in: engine))
                #expect(result.rowsRead == 2)
                #expect(result.table.filteredRows == 1)
                #expect(result.table[1, "total"] == .number(try JSONNumber(parsing: "0.3")))
                #expect(try await result.keys(ofRow: 0, in: engine) == [0, 1, 2])
            }
        }
    }

    /// Row numbers go on in the next file, also after one without rows.
    @Test func numbersTheRowsAcrossFiles() async throws {
        try await withEngine { engine, folder in
            let paths = ["b", "empty", "a"].map { "\(folder)/\($0).parquet" }
            try await engine.writeParquet("SELECT range AS n FROM range(3)", to: paths[0])
            try await engine.writeParquet("SELECT range AS n FROM range(0)", to: paths[1])
            try await engine.writeParquet("SELECT range AS n FROM range(2, 5)", to: paths[2])
            let definition = PivotDefinition(filter: [.init("n", .isEqual(2))], measures: [.init("count", .count)])
            let result = try await definition.evaluate(ColumnarPivotSource(parquet: paths), in: engine)
            #expect(try await result.keys(ofRow: 0, in: engine) == [2, 3])

            // The numbers of a file's own column aren't the positions of its rows.
            let named = "\(folder)/named.parquet"
            try await engine.writeParquet("SELECT 7 AS file_row_number", to: named)
            try await expectFailure(.contradiction, at: "key", .init(measures: [.init("count", .count)]), .init(parquet: [named]), in: engine)
        }
    }

    @Test func readsARevision() async throws {
        try await withEngine { engine, folder in
            let revision = try await engine.publish([.put("all", sql: "SELECT 1 AS n UNION ALL SELECT 2")], to: "\(folder)/numbers", after: nil)
            let result = try await PivotDefinition(measures: [.init("total", .sum, of: "n")]).evaluate(ColumnarPivotSource(revision), in: engine)
            #expect(result.table[0, "total"] == 3)
        }
    }

    @Test func gathersTheTimesOfADay() async throws {
        let engine = try await engine("""
            CREATE TABLE visits AS SELECT CAST(TIMESTAMP '2026-01-31' + to_minutes(range) AS TIMESTAMPTZ) AS at,
                strftime(TIMESTAMP '2026-01-31' + to_minutes(range), '%Y-%m-%dT%H:%M:%SZ') AS written FROM range(2880)
            """)
        for column in ["at", "written"] {
            for (part, rows) in [(PivotDefinition.DatePart.month, 2), (.hour, 48)] {
                let result = try await PivotDefinition(derive: [.init("part", from: column, .datePart(part))], groupBy: ["part"],
                                                       measures: [.init("count", .count)]).evaluate(.init(table: "visits"), in: engine)
                #expect(result.rowsRead == rows, "\(part) of \(column)")
                #expect(result.table[0, "count"] == (part == .month ? 1440 : 120))
            }
        }
    }

    @Test func sumsBeyondTheDatabasesIntegers() async throws {
        let engine = try await engine(
            "CREATE TABLE sizes (small UBIGINT, large HUGEINT, exact DECIMAL(38, 2))",
            """
            INSERT INTO sizes VALUES (18446744073709551615, 170141183460469231731687303715884105727, 999999999999999999999999999999999999.99),
                (18446744073709551615, 170141183460469231731687303715884105727, 999999999999999999999999999999999999.99), (1, 1, 0.01)
            """)
        let result = try await PivotDefinition(measures: [.init("small", .sum, of: "small"), .init("large", .sum, of: "large"),
                                                          .init("exact", .sum, of: "exact")]).evaluate(.init(table: "sizes"), in: engine)
        #expect(try result.table.rows[0].values == [number("36893488147419103231"), number("340282366920938463463374607431768211455"),
                                                    number("1999999999999999999999999999999999999.99")])
    }

    /// 2^53 + 1 isn't a `Double`, and 0.1 isn't one either.
    @Test func comparesNumbersExactly() async throws {
        let engine = try await engine(
            "CREATE TABLE numbers (id BIGINT, price DECIMAL(9, 2), ratio DOUBLE, part FLOAT)",
            "INSERT INTO numbers VALUES (9007199254740992, 0.10, 0.1, 0.1), (9007199254740993, 0.11, 0.3, 0.3), (9007199254740994, 0.12, 0.7, 0.7)")
        func count(_ column: String, _ test: PivotDefinition.Condition.Test) async throws -> JSON? {
            let result = try await PivotDefinition(filter: [.init(column, test)], measures: [.init("n", .count)]).evaluate(.init(table: "numbers"), in: engine)
            #expect(result.rowsRead <= 1)
            return result.table[0, "n"]
        }
        #expect(try await count("id", .isEqual(number("9007199254740993"))) == 1)
        #expect(try await count("id", .isGreater(number("9007199254740992.5"))) == 2)
        #expect(try await count("price", .isAtMost(number("0.115"))) == 2)
        #expect(try await count("price", .isEqual(number("0.115"))) == 0)
        for column in ["ratio", "part"] {
            #expect(try await count(column, .isEqual(number("0.1"))) == 1)
            #expect(try await count(column, .isGreater(number("0.3"))) == 1)
            #expect(try await count(column, .isAtLeast(number("0.3"))) == 2)
            #expect(try await count(column, .isLess(number("0.10000000000000001"))) == 1)
        }
    }

    @Test func writesEveryType() async throws {
        let engine = try await engine("CREATE TYPE size AS ENUM ('large', 'a, b')", """
            CREATE TABLE types AS SELECT UUID '6F1A8C1E-0000-4000-8000-0000000000AA' AS id, 'large'::size AS size, TIME '09:30:00' AS time,
                TIMESTAMP_NS '2026-01-31 09:30:00.123456789' AS precise, TIMESTAMP_S '2026-01-31 09:30:00' AS second,
                TIMESTAMPTZ '2026-01-31 09:30:00+02' AS instant, 12.10::DECIMAL(9, 2) AS price, 0.1::FLOAT AS part, 200::UTINYINT AS byte
            """)
        let columns = ["id", "size", "time", "precise", "second", "instant", "price", "part", "byte"]
        let result = try await PivotDefinition(select: columns).evaluate(.init(table: "types"), in: engine)
        #expect(try result.table.rows[0].values == [
            "6f1a8c1e-0000-4000-8000-0000000000aa", "large", "09:30:00", "2026-01-31T09:30:00.123456789", "2026-01-31T09:30:00",
            "2026-01-31T07:30:00+00:00", number("12.1"), number("0.1"), 200])
        let extremes = try await PivotDefinition(measures: columns.map { .init($0, .max, of: $0) }).evaluate(.init(table: "types"), in: engine)
        #expect(extremes.rowsRead == 1)
        #expect(extremes.table.rows[0].values == result.table.rows[0].values)
    }

    @Test func readsAViewByItsKey() async throws {
        let engine = try await engine(
            "CREATE TABLE sales AS SELECT * FROM (VALUES (11, 'North', 20.0), (12, 'South', 0.5), (13, 'North', 47.0)) AS s(id, region, amount)",
            "CREATE VIEW large AS SELECT * FROM sales WHERE amount > 1")
        let definition = PivotDefinition(groupBy: ["region"], measures: [.init("total", .sum, of: "amount")])
        let result = try await definition.evaluate(.init(table: "large", key: "id"), in: engine)
        #expect(result.table.rows.map(\.values) == [["North", 67]])
        #expect(try await result.keys(ofRow: 0, in: engine) == [11, 13])
        try await expectFailure(.contradiction, at: "key", definition, .init(table: "large"), in: engine)
        try await expectFailure(.contradiction, at: "key", definition, .init(table: "large", key: "region"), in: engine)
        try await expectFailure(.unknownColumn, at: "key", definition, .init(table: "large", key: "rowid"), in: engine)
    }

    /// The names are also ones that the statements use themselves.
    @Test func quotesNames() async throws {
        let engine = try await engine(#"CREATE TABLE "odd ""table""; --" ("a ""b""" VARCHAR, k INTEGER, d0 DOUBLE, w0 INTEGER)"#,
                                      #"INSERT INTO "odd ""table""; --" VALUES ('x', 7, 0.5, 1), ('x', 8, 0.25, 1), ('y', 9, 1, 1)"#)
        let definition = PivotDefinition(filter: [.init("a \"b\"", .isEqual("x"))], groupBy: ["a \"b\"", "w0"],
                                         measures: [.init("total", .sum, of: "d0"), .init("least", .min, of: "k")])
        let result = try await definition.evaluate(ColumnarPivotSource(table: "odd \"table\"; --"), in: engine)
        #expect(try result.table.rows.map(\.values) == [["x", 1, number("0.75"), 7]])
        #expect(try await result.keys(ofRow: 0, in: engine) == [0, 1])
    }

    @Test func refusesWhatIsNotJSON() async throws {
        let engine = try await engine("""
            CREATE TABLE files AS SELECT * FROM (VALUES ('a', [1], 1.0::DOUBLE, DATE '2026-01-05'), ('b', [2, 3], 'nan', DATE '0044-03-15 (BC)'),
                ('c', NULL, 'infinity', NULL)) AS f(name, tags, size, day)
            """)
        let source = ColumnarPivotSource(table: "files")
        try await expectFailure(.wrongType, at: "rows", .init(groupBy: ["tags"]), source, in: engine)
        try await expectFailure(.wrongType, at: "rows", .init(measures: [.init("last", .max, of: "tags")]), source, in: engine)
        for operation in [Measure.Operation.sum, .max, .countDistinct] {
            try await expectFailure(.wrongType, at: "rows", .init(measures: [.init("m", operation, of: "size")]), source, in: engine, row: 1)
        }
        try await expectFailure(.wrongType, at: "rows", .init(filter: [.init("size", .isGreater(0))], select: ["name"]), source, in: engine, row: 1)
        try await expectFailure(.wrongType, at: "rows", .init(measures: [.init("first", .min, of: "day")]), source, in: engine, row: 1)
        try await expectFailure(.wrongType, at: "rows", .init(filter: [.init("day", .isLess("2026-01-01"))], select: ["name"]), source, in: engine, row: 1)
        // The value isn't needed to count it or to see that it is there.
        let count = try await PivotDefinition(filter: [.init("tags", .isPresent)], measures: [.init("lists", .count, of: "tags")]).evaluate(source, in: engine)
        #expect(count.table[0, "lists"] == 2)
    }

    @Test func namesMistakes() async throws {
        let engine = try await engine("CREATE TABLE prices AS SELECT CASE WHEN range >= 4 THEN 'free' END AS price, range AS n FROM range(200000)")
        let source = ColumnarPivotSource(table: "prices"), count = Measure("count", .count)
        await #expect(throws: ColumnarError.self) { try await PivotDefinition(measures: [count]).evaluate(.init(table: "nothing"), in: engine) }
        try await expectFailure(.unknownColumn, at: "groupBy[0]", .init(groupBy: ["Price"]), source, in: engine)
        try await expectFailure(.unknownColumn, at: "columns", .init(measures: [count]), .init(table: "prices", columns: [.init("amount")]), in: engine)
        // The row is the first text's, and no other row has to leave the database for it.
        try await expectFailure(.wrongType, at: "filter[1]", .init(filter: [.init("n", .isAtLeast(3)), .init("price", .isLess(3))], select: ["n"]),
                                source, in: engine, limits: PivotLimits(sourceRows: 10), row: 4)
        try await expectFailure(.wrongType, at: "measures[0]", .init(measures: [.init("total", .sum, of: "price")]), source, in: engine, row: 4)
    }

    @Test func boundsTheRowsThatLeaveTheDatabase() async throws {
        let engine = try await engine("CREATE TABLE numbers AS SELECT range AS n, range % 4 AS part FROM range(1000)")
        let source = ColumnarPivotSource(table: "numbers"), limits = PivotLimits(sourceRows: 4), total = Measure("total", .sum, of: "n")
        let grouped = try await PivotDefinition(groupBy: ["part"], measures: [total]).evaluate(source, in: engine, limits: limits)
        #expect(grouped.table.rows.count == 4)
        await #expect(throws: ColumnarError.tooManyRows(limit: 4)) { try await grouped.keys(ofRow: 0, in: engine) }
        try await expectFailure(.limitExceeded, at: "rows", .init(select: ["part"]), source, in: engine, limits: limits)
        try await expectFailure(.limitExceeded, at: "rows", .init(groupBy: ["n"], measures: [total]), source, in: engine, limits: limits)
    }
}
#endif
