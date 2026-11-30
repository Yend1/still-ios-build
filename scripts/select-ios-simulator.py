"""Choose an available iPhone, preferring the newest available Duo."""
import json
import re
import sys


def select_device(devices, preferred_version=None, rotating_phone=False):
    runtimes = []
    for key, entries in devices.items():
        # Xcode may append a hardware identifier after the numeric iOS version.
        match = re.search(r"\.iOS-(\d+(?:-\d+)*)", key)
        if match:
            version = tuple(int(n) for n in match.group(1).split("-"))
            runtimes.append((version, key, entries))
    fallback = None
    for _, runtime, entries in sorted(
        runtimes, key=lambda item: (item[0] == preferred_version, item[0], item[1]), reverse=True
    ):
        phones = [d for d in entries if "iPhone" in d.get("name", "") and d.get("isAvailable", True) and d.get("udid")]
        if rotating_phone:
            phones = [phone for phone in phones if "Duo" not in phone["name"]]
        phones.sort(key=lambda d: ("Duo" not in d["name"], d["name"], d["udid"]))
        if not phones:
            continue
        if rotating_phone or "Duo" in phones[0]["name"]:
            return runtime, phones[0]
        if fallback is None:
            fallback = runtime, phones[0]
    if fallback is not None:
        return fallback
    raise ValueError("No available iPhone simulator. Install an iOS runtime in Xcode.")


if __name__ == "__main__":
    try:
        preferred_version = tuple(map(int, sys.argv[1].split("."))) if len(sys.argv) > 1 else None
        runtime, device = select_device(json.load(sys.stdin)["devices"], preferred_version,
                                        rotating_phone="reader" in sys.argv[2:])
    except (ValueError, KeyError) as error:
        sys.exit(str(error))
    print(f"Selected {device['name']} in {runtime}", file=sys.stderr)
    print(device["udid"])
