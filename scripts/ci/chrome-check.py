"""Check, from inside a bot computer, what its Chrome policies do (scripts/ci/test-isolation.sh).

Run as the computer's user with the computer's own Python and Playwright:

    docker exec -i -u computer <computer> python - policy < scripts/ci/chrome-check.py
    docker exec -i -u computer <computer> python - bench URL... < scripts/ci/chrome-check.py

It starts the computer's Google Chrome headless, on a throwaway profile in /tmp: the
managed policies (/etc/opt/chrome/policies/managed) hold for every Chrome on the
machine, so this is the bot's browser's configuration without touching the bot's
profile or windows. Prints one JSON object.

`policy`: the JIT (WebAssembly is gone and a hot loop is slower when it is off), an
extension install (CDP `Extensions.loadUnpacked`, refused by ExtensionInstallBlocklist),
Safe Browsing's test page (an interstitial when protection is on), and a PDF download.
`bench`: how long each URL takes to load (`load` event) and a JavaScript loop's time.
"""

from __future__ import annotations

import asyncio
import json
import sys
import tempfile
import time
from pathlib import Path
from typing import Any

from playwright.async_api import async_playwright

LOOP = (
    "() => { const s = performance.now(); let x = 0;"
    " for (let i = 0; i < 2e7; i++) { x += Math.sqrt(i) % 7; }"
    " return Math.round(performance.now() - s); }"
)
PDF = "https://www.w3.org/WAI/ER/tests/xhtml/testfiles/resources/pdf/dummy.pdf"


async def browser(pw: Any, profile: str, *extra: str) -> Any:
    return await pw.chromium.launch_persistent_context(
        profile,
        executable_path="/usr/bin/google-chrome",
        headless=True,
        accept_downloads=True,
        args=["--no-first-run", *extra],
    )


async def policy() -> dict[str, Any]:
    out: dict[str, Any] = {}
    async with async_playwright() as pw:
        with tempfile.TemporaryDirectory(dir="/tmp") as profile:
            context = await browser(pw, profile, "--enable-unsafe-extension-debugging")
            page = await context.new_page()
            # On a site: the JIT setting is a content setting, applied per site.
            await page.goto("https://example.com", timeout=30000)
            out["wasm"] = await page.evaluate("typeof WebAssembly")
            out["loop_ms"] = await page.evaluate(LOOP)
            # An extension, from a folder: what an install would put in the profile.
            ext = Path(profile) / "ext"
            ext.mkdir()
            (ext / "manifest.json").write_text(
                json.dumps({"manifest_version": 3, "name": "isotest", "version": "1.0"})
            )
            session = await context.new_cdp_session(page)
            try:
                got = await session.send("Extensions.loadUnpacked", {"path": str(ext)})
                out["extension"] = f"INSTALLED {got}"
            except Exception as exc:  # the refusal is the expected outcome
                out["extension"] = f"refused: {str(exc).splitlines()[0][:160]}"
            # Safe Browsing's own test page for malware.
            try:
                await page.goto(
                    "https://testsafebrowsing.appspot.com/s/malware.html", timeout=30000
                )
                out["safe_browsing"] = f"page opened: {await page.title()!r}"
            except Exception as exc:
                out["safe_browsing"] = f"blocked: {str(exc).splitlines()[0][:160]}"
            # A PDF, downloaded the way a bot's click on a link does.
            try:
                await page.goto("https://example.com", timeout=30000)
                async with page.expect_download(timeout=60000) as made:
                    await page.evaluate(
                        "url => { const a = document.createElement('a'); a.href = url;"
                        " a.download = 'dummy.pdf'; document.body.appendChild(a); a.click(); }",
                        PDF,
                    )
                download = await made.value
                path = await download.path()
                size, head = await asyncio.to_thread(_size_and_head, path)
                out["pdf"] = f"downloaded {size} bytes, {head!r}"
            except Exception as exc:
                out["pdf"] = f"FAILED: {str(exc).splitlines()[0][:160]}"
            await context.close()
    return out


def _size_and_head(path: Path | None) -> tuple[int, bytes]:
    """A downloaded file's size and first bytes (off the event loop)."""
    if not path:
        return 0, b""
    data = Path(path).read_bytes()
    return len(data), data[:5]


async def bench(urls: list[str]) -> dict[str, Any]:
    out: dict[str, Any] = {}
    async with async_playwright() as pw:
        with tempfile.TemporaryDirectory(dir="/tmp") as profile:
            context = await browser(pw, profile)
            page = await context.new_page()
            await page.goto("https://example.com", timeout=30000)
            out["wasm"] = await page.evaluate("typeof WebAssembly")
            out["loop_ms"] = await page.evaluate(LOOP)
            for url in urls:
                started = time.monotonic()
                try:
                    await page.goto(url, wait_until="load", timeout=60000)
                    out[url] = round(time.monotonic() - started, 2)
                except Exception as exc:
                    out[url] = f"error: {str(exc).splitlines()[0][:80]}"
            await context.close()
    return out


def main() -> None:
    what = sys.argv[1] if len(sys.argv) > 1 else "policy"
    result = asyncio.run(policy() if what == "policy" else bench(sys.argv[2:]))
    print(json.dumps(result))


if __name__ == "__main__":
    main()
