#!/usr/bin/env python3
# Terraform external data source helper: compute a SHA-512 crypt password hash
# ($6$...) from a plaintext password, so the cloud-init snippet stores only the
# hash (never the plaintext). Invoked by modules/node via `data "external"`.
#
# Input (stdin, JSON): {"password": "<plaintext>", "salt": "<16 chars>"}
# Output (stdout, JSON): {"hash": "$6$..."}  (empty password => empty hash)
#
# The caller passes a DETERMINISTIC salt (derived from the VM name) so the hash
# is stable across plans (no perpetual diff).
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
