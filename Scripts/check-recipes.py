#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Holds the results of Examples/recipes.json against Swift-Diagram-Catalog.

    RECIPE_OUTPUT=/tmp swift test --filter recipesRun
    python3 Scripts/check-recipes.py /tmp/results.json path/to/Swift-Diagram-Catalog

Every result has to fit the data schema of its type, and every type that the
catalogue wants computed beforehand needs a recipe. Needs jsonschema.
"""
import json
import sys
from pathlib import Path

import jsonschema

results = json.loads(Path(sys.argv[1]).read_text())
catalog = Path(sys.argv[2]) / "Sources/DiagramProfiles/Catalog"
problems = []
for result in results:
    contract = catalog / "contracts" / f"{result['type']}.json"
    if not contract.exists():
        problems.append(f"{result['type']}: the catalogue has no such type")
        continue
    schema = json.loads(contract.read_text())["dataSchema"]
    for error in jsonschema.Draft202012Validator(schema).iter_errors(result["data"]):
        problems.append(f"{result['type']}: {'/'.join(map(str, error.path))}: {error.message}")

preparations = json.loads((catalog / "preparations.json").read_text())["preparations"]
wanted = {name for name, preparation in preparations.items()
          if preparation.get("by") == "caller" and preparation["kind"] in ("tabular", "statistical")}
problems += [f"{name}: no recipe" for name in sorted(wanted - {result["type"] for result in results})]

print("\n".join(problems) or f"{len(results)} recipes fit {len(wanted)} types.")
sys.exit(bool(problems))
