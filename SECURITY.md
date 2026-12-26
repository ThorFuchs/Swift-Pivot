# Security

Report a vulnerability through [GitHub's private vulnerability reporting](https://github.com/ThorFuchs/Swift-Pivot/security/advisories/new), not in a public issue. Include the definition, the smallest rows that show the problem, the version and the platform. Leave out confidential data.

Fixes go into the latest release.

Definitions and rows may come from people or programs you don't trust. These would be vulnerabilities:

- A crash, or an evaluation whose time or memory isn't bounded by the `PivotLimits`, the task's cancellation and the size of the input.
- A definition or a value that reaches SQLite as part of a statement, or that reads another table than the one named by the `SQLitePivotSource`.

The package reads no files and opens no connections. Who may see a row is up to the application: a result holds values of the rows it was given.
