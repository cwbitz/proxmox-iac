#!/bin/sh
# smartctl textfile collector for node_exporter (prometheus-community metric names).
set -eu
D=/var/lib/prometheus/node-exporter
install -d -m 0755 "$D"
TMP=$(mktemp "$D/.smartctl.XXXXXX")
trap 'rm -f "$TMP"' EXIT
python3 - "$TMP" <<'PY'
import glob
import json
import os
import subprocess
import sys

out = sys.argv[1]
lines = []


def esc(value):
    return str(value).replace("\\", "\\\\").replace('"', '\\"').replace("\n", " ")


def emit(name, labels, value):
    lbl = ",".join(f'{k}="{esc(v)}"' for k, v in labels.items())
    lines.append(f"{name}{{{lbl}}} {value}")


devices = sorted(glob.glob("/dev/sd?") + glob.glob("/dev/nvme[0-9]n[0-9]"))
for dev in devices:
    name = os.path.basename(dev)
    try:
        proc = subprocess.run(
            ["smartctl", "-j", "-n", "standby", "-i", "-H", "-A", "-l", "error", dev],
            capture_output=True, text=True, timeout=25,
        )
        data = json.loads(proc.stdout or "{}")
    except Exception:
        continue
    if not data.get("model_name"):
        continue
    emit("smartctl_device", {
        "device": name,
        "model_name": data.get("model_name", ""),
        "serial_number": data.get("serial_number", ""),
        "firmware_version": data.get("firmware_version", ""),
        "type": (data.get("device") or {}).get("protocol", ""),
    }, 1)
    capacity = (data.get("user_capacity") or {}).get("bytes")
    if capacity is not None:
        emit("smartctl_device_capacity_bytes", {"device": name}, capacity)
    passed = (data.get("smart_status") or {}).get("passed")
    if passed is not None:
        emit("smartctl_device_smart_status", {"device": name}, 1 if passed else 0)
    temp = (data.get("temperature") or {}).get("current")
    if temp is not None:
        emit("smartctl_device_temperature", {"device": name, "temperature_type": "current"}, temp)
    power_on = data.get("power_on_time") or {}
    if power_on.get("hours") is not None:
        seconds = power_on["hours"] * 3600 + (power_on.get("minutes") or 0) * 60
        emit("smartctl_device_power_on_seconds", {"device": name}, seconds)
    used = (data.get("nvme_smart_health_information_log") or {}).get("percentage_used")
    if used is not None:
        emit("smartctl_device_percentage_used", {"device": name}, used)
    errors = ((data.get("ata_smart_error_log") or {}).get("summary") or {}).get("count")
    if errors is not None:
        emit("smartctl_device_num_err_log_entries", {"device": name}, errors)
    for attr in ((data.get("ata_smart_attributes") or {}).get("table") or []):
        raw = (attr.get("raw") or {}).get("value")
        if raw is None:
            continue
        emit("smartctl_device_attribute", {
            "device": name,
            "attribute_name": attr.get("name", ""),
            "attribute_id": attr.get("id", ""),
            "attribute_value_type": "raw",
        }, raw)

with open(out, "w", encoding="utf-8") as fh:
    fh.write("\n".join(lines) + ("\n" if lines else ""))
PY
chmod 0644 "$TMP"
mv "$TMP" "$D/smartctl.prom"
trap - EXIT
