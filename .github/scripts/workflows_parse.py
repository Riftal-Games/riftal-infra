import pathlib
import sys

import yaml

root = pathlib.Path(sys.argv[1]) if len(sys.argv) > 1 else pathlib.Path(".github/workflows")
files = sorted(root.glob("*.yml")) + sorted(root.glob("*.yaml"))
if not files:
    sys.exit(f"no workflow files under {root}")

bad = 0
for path in files:
    try:
        doc = yaml.safe_load(path.read_text(encoding="utf-8"))
    except yaml.YAMLError as err:
        print(f"::error file={path}::{path} is not valid YAML: {err}")
        bad += 1
        continue
    if not isinstance(doc, dict) or "jobs" not in doc:
        print(f"::error file={path}::{path} has no jobs mapping")
        bad += 1

sys.exit(1 if bad else 0)
