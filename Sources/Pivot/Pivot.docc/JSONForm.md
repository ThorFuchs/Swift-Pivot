# The JSON form

How definitions are stored, checked before they run, and kept readable by later versions.

## Overview

``PivotDefinition/init(json:)`` reads a definition and ``PivotDefinition/json`` writes it. Reading what was written gives an equal definition.

The parser takes nothing it doesn't understand. An unknown member, a misspelt operation or a text in place of a number is a ``PivotError`` with the code ``PivotError/Code/malformedDefinition`` and a path such as `measures[0].column`.

### The schema

A JSON Schema (2020-12) of the pipeline and of both kinds of definition is published at [pipeline.schema.json](https://thorfuchs.github.io/Swift-Pivot/pipeline.schema.json). An editor can complete and check definitions with it, and a language model can be held to it. The tests change thousands of definitions in small ways and expect the schema and the parser to agree on each. What depends on the data, such as whether a column exists, only the evaluation can tell.

### What stays the same

From 1.0, these hold until the next major version:

- A definition that can be read today can be read by every later version, and gives the same table for the same rows. The exception is a mistake in the computation, whose correction the changelog names.
- Minor versions can add steps, operations and members. An older version refuses a definition that uses them.
- The codes of ``PivotError`` keep their names. The messages can change.
- Enumerations such as ``PivotDefinition/Measure/Operation`` can get new cases, so a `switch` over them needs a `default`.
