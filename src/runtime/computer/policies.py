"""Chrome's managed policies on a computer: the image's, plus the server's settings.

The image carries the policies every computer has (`docker/computer/chrome-policies.json`,
read-only at `/usr/share/orgbots/chrome-policies.json`): no password manager, no
extensions, no sync or Google sign-in, Safe Browsing, dangerous downloads blocked, and
a URL blocklist of loopback, cloud metadata and Docker's own names. The server adds two
things when a computer starts (`runtime.gateway.computers`, as environment variables):

- `COMPUTER_CHROME_JIT` — `off` (the default): `DefaultJavaScriptJitSetting: 2`, every
  page's JavaScript interpreted, never compiled. Most V8 exploits need the JIT. `on`:
  Chrome's default, the JIT for every site.
- `COMPUTER_URL_BLOCKLIST` — more URL patterns, comma separated (an operator's internal
  hosts and admin pages), added to the image's list.
- `COMPUTER_CHROME_LOCKDOWN` — `on` (the default) keeps the image's Safe Browsing,
  download, extension, sync and sign-in policies (`LOCKDOWN`); `off` leaves them out,
  as before they were added.

`start-computer` runs this before Chrome starts:

    python -m runtime.computer.policies /usr/share/orgbots/chrome-policies.json \\
        /etc/opt/chrome/policies/managed/computer.json

and refuses to start the computer if it fails: Chrome is never started without them.
The folder is the computer user's own (a tmpfs when the root file system is read-only),
so the file is written by the same user Chrome runs as. That is no weaker than before:
a process that runs as that user — Chrome's browser process — could already do anything
its policies forbid without asking them. Pages and bots' commands cannot write it.
"""

from __future__ import annotations

import json
import os
import sys
from collections.abc import Mapping
from pathlib import Path
from typing import Any

JIT_BLOCKED = 2
"""`DefaultJavaScriptJitSetting`: 1 allows the JIT on every site, 2 blocks it."""

LOCKDOWN = (
    "SafeBrowsingProtectionLevel",
    "DownloadRestrictions",
    "ExtensionInstallBlocklist",
    "SyncDisabled",
    "BrowserSignin",
)
"""The image's policies `COMPUTER_CHROME_LOCKDOWN=off` leaves out."""


def merged(base: Mapping[str, Any], env: Mapping[str, str]) -> dict[str, Any]:
    """The image's policies with the server's settings applied."""
    out = dict(base)
    if env.get("COMPUTER_CHROME_LOCKDOWN", "on").strip().lower() in ("off", "false", "0", "no"):
        for name in LOCKDOWN:
            out.pop(name, None)
    jit = env.get("COMPUTER_CHROME_JIT", "off").strip().lower()
    if jit in ("on", "true", "1", "yes"):
        out.pop("DefaultJavaScriptJitSetting", None)
    else:
        out["DefaultJavaScriptJitSetting"] = JIT_BLOCKED
    extra = [p.strip() for p in env.get("COMPUTER_URL_BLOCKLIST", "").split(",") if p.strip()]
    blocklist = list(out.get("URLBlocklist") or [])
    for pattern in extra:
        if pattern not in blocklist:
            blocklist.append(pattern)
    out["URLBlocklist"] = blocklist
    return out


def write(base_file: Path, target: Path, env: Mapping[str, str]) -> dict[str, Any]:
    """Write the merged policies to `target` (beside it first, then renamed), read-only."""
    policies = merged(json.loads(base_file.read_text()), env)
    target.parent.mkdir(parents=True, exist_ok=True)
    partial = target.with_name(f".{target.name}.part")
    # One left read-only by a start that died before its rename would refuse the write.
    partial.unlink(missing_ok=True)
    partial.write_text(json.dumps(policies, indent=2, sort_keys=True))
    partial.chmod(0o444)
    os.replace(partial, target)
    return policies


def main() -> None:
    if len(sys.argv) != 3:
        sys.exit("usage: python -m runtime.computer.policies BASE.json TARGET.json")
    policies = write(Path(sys.argv[1]), Path(sys.argv[2]), os.environ)
    jit = "off" if policies.get("DefaultJavaScriptJitSetting") == JIT_BLOCKED else "on"
    print(
        f"policies: {len(policies)} Chrome policies in {sys.argv[2]}; JIT {jit}; "
        f"{len(policies['URLBlocklist'])} blocked URL patterns"
    )


if __name__ == "__main__":
    main()
