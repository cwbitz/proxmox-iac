#!/usr/bin/env python3
import json
import subprocess
import sys


def main() -> int:
    try:
        query = json.load(sys.stdin)
    except Exception:
        query = {}
    password = query.get("password", "") or ""
    salt = query.get("salt", "") or ""
    if not password:
        print(json.dumps({"hash": ""}))
        return 0
    if not salt:
        print(json.dumps({"error": "missing salt"}), file=sys.stderr)
        print(json.dumps({"hash": ""}))
        return 1
    result = subprocess.run(
        ["openssl", "passwd", "-6", "-salt", salt, "-stdin"],
        input=password.encode(),
        capture_output=True,
        check=False,
    )
    if result.returncode != 0:
        print(json.dumps({"hash": ""}))
        return 1
    print(json.dumps({"hash": result.stdout.decode().strip()}))
    return 0


if __name__ == "__main__":
    sys.exit(main())
