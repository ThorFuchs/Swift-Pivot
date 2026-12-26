# Working in this repository

Read [CONTRIBUTING.md](CONTRIBUTING.md) first: the checks, and what a change has to keep.

- Tests: `swift test`, and `swift test --traits SQLite --filter PivotSQLiteTests` with its own `--scratch-path`, because the trait changes the build.
- Expected numbers in tests come from a source outside this package: worked out by hand, or `Scripts/statistics-reference.py`. Don't copy them from the output.
- A change to the JSON form touches the parser, the writer, the schema, the documentation and the changelog together.
- Only the maintainer decides on a release. Don't change `VERSION` without being asked.
