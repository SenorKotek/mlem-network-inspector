#!/usr/bin/env python3
"""Check that both supported languages cover the keys used by the app."""

import json
import re
from pathlib import Path


root = Path(__file__).resolve().parents[1]
source = root / "Sources"
catalog = json.loads((source / "Resources/Localizable.xcstrings").read_text(encoding="utf-8"))
keys = catalog["strings"]
namespaces = set(key.split(".", 1)[0] for key in keys)
references = set()
for file in source.rglob("*.swift"):
    strings = re.findall(r'"((?:[a-z][A-Za-z]*\.)+[A-Za-z0-9]+)"', file.read_text(encoding="utf-8"))
    references.update(key for key in strings if key.split(".", 1)[0] in namespaces)

families = {
    "category": "ai social media games dev regional",
    "compare": "latest baseline prior",
    "confidence": "confirmed possible unavailable",
    "error": "invalidURL invalidCatalog duplicateName invalidValue invalidSpeedServer",
    "event": "configuration ipChanged wentDown recovered slow normalLatency slept woke",
    "failure": (
        "dns dnsTimeout noAddress tcp tcpTimeout refused reset tls certificate http timeout "
        "networkUnreachable hostUnreachable unexpected redirects offline responseLimit cancelled other"
    ),
    "integrity": (
        "ip4 ip6 ip4Unavailable ip6Unavailable ip4.matched ip6.matched ip4.mismatch ip6.mismatch "
        "ip4.changed ip6.changed"
    ),
    "interface": "wifi ethernet loopback virtual other",
    "mode": "mlem blep derp",
    "proxy": "http https socks keep replace remove",
    "section": "overview services speed diagnostics profiles comparison history settings help",
    "settings.erase": "history all",
    "sort": "name status latency",
    "state": "ready partial down untested checking",
    "theme": "system light dark",
    "speed": "download upload",
    "speed.phase": "latency download upload",
    "speed.plan": "quick standard fast custom",
}
for family, members in families.items():
    references.update(f"{family}.{member}" for member in members.split())
references.add("services.count %lld")
references.difference_update({"network.slash", "speed.cloudflare.com"})  # SF Symbol and endpoint host.

problems = []
for key in sorted(references - keys.keys()):
    problems.append(f"Missing key {key}")
for key, entry in keys.items():
    for locale, forms in (("en", ("one", "other")), ("ru", ("one", "few", "many", "other"))):
        translation = entry.get("localizations", {}).get(locale, {})
        units = [translation.get("stringUnit", {})]
        if key == "services.count %lld":
            plurals = translation.get("variations", {}).get("plural", {})
            units = [plurals.get(form, {}).get("stringUnit", {}) for form in forms]
        if any(unit.get("state") != "translated" or not unit.get("value", "").strip() for unit in units):
            problems.append(f"Missing or incomplete {locale} translation for {key}")
if problems:
    raise SystemExit("\n".join(problems))
print(f"Verified {len(keys)} keys in English and Russian, including plural forms.")
