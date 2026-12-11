"""Compare every shipped RT_GROUP_ICON frame against the original application."""
from collections import Counter
import importlib.util
import json
from pathlib import Path
import sys


def main() -> int:
    if len(sys.argv) < 5:
        raise SystemExit("usage: verify-icons.py checker.py original.ico app.exe other.exe [...]")
    checker, source, app, *targets = map(Path, sys.argv[1:])
    spec = importlib.util.spec_from_file_location("devtools_paf_check", checker)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    expected = Counter(module.ico_frames(source))
    if not expected or Counter(module.pe_icon_frames(app)) != expected:
        raise SystemExit(f"{app.name} does not embed the original icon frames.")
    report = {}
    for target in [app, *targets]:
        actual = Counter(module.pe_icon_frames(target))
        if actual != expected:
            raise SystemExit(f"{target.name} icon differs from the original app icon.")
        report[target.name] = [
            {"width": width, "height": height, "bitDepth": bits, "sha256": digest}
            for width, height, bits, digest in sorted(actual.elements())
        ]
    print(json.dumps(report, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
