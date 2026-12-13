"""Where a profile's browser comes from.

`Computer` owns screens, actions and takeover; an **engine** owns the browser under
them: how it is started for a profile, how a screen's page is opened in it, and how it
is stopped. Two engines, one interface:

- **`PlaywrightChromium`** — Playwright's own launch: a test harness's browser, headless
  by default, a fixed 1280x800 viewport. What the tests and a machine without Docker use.
- **`DesktopChrome`** — the bots' computer: Google Chrome as a person runs it, in windows
  on the computer's display (`DISPLAY`), with its own profile directory, and nothing on
  its command line but what this module puts there — none of the switches a test harness
  adds (`--enable-automation`, `--headless`, a fake screen size, a software GPU), and
  `navigator.webdriver` false, as it is in a person's Chrome. Each
  screen is its own window, so every bot's page is the visible tab of a window and keeps
  rendering, the way it would on a person's desktop. Runs in `docker/computer`.

`engine_from_env()` picks one: `COMPUTER_BROWSER=desktop` or `playwright` (the default).

A desktop also has a mouse of its own (`Pointer`): the X server's, driven through
xdotool. A person holding a screen moves and presses with it rather than over the
DevTools protocol, because a protocol click is not a real one inside a cross-site
frame — its screen coordinates are the frame's, not the screen's — and that is the
first thing Cloudflare's "Verify you are human" box checks. Through the X server the
person's click is the same event a mouse on the machine would make.
"""

from __future__ import annotations

import asyncio
import contextlib
import os
import shlex
import shutil
from pathlib import Path
from typing import Any

from playwright.async_api import BrowserContext, Page, Playwright, async_playwright
from playwright.async_api import Error as PlaywrightError

PLAYWRIGHT_VIEWPORT = {"width": 1280, "height": 800}
_KEPT_FROM_BROWSER = ("COMPUTER_TOKEN", "COMPUTER_SIGNING_KEY")
_SECRET_SUFFIXES = ("_TOKEN", "_KEY", "_SECRET", "_SECRETS", "_PASSWORD", "_KEYS")


def browser_env(**extra: str) -> dict[str, str | float | bool]:
    """The environment a browser starts with: this process's, less everything that is
    a credential — the computer's token and signing key, every `RUNTIME_*` variable (the
    computer is often started with the runtime's `.env` exported), and anything named
    like a token, key, secret or password. A page that gets code running in the
    browser must not find them in its environment."""
    env: dict[str, str | float | bool] = {
        k: v
        for k, v in os.environ.items()
        if k not in _KEPT_FROM_BROWSER
        and not k.startswith("RUNTIME_")
        and not k.upper().endswith(_SECRET_SUFFIXES)
    }
    env.update(extra)
    return env


STALE_LOCKS = ("SingletonLock", "SingletonSocket", "SingletonCookie")


class Engine:
    """A browser per profile. Subclasses say how one is started."""

    name = "engine"

    def __init__(self) -> None:
        self._pw: Playwright | None = None
        self._lock = asyncio.Lock()

    async def _playwright(self) -> Playwright:
        async with self._lock:
            if self._pw is None:
                self._pw = await async_playwright().start()
            return self._pw

    async def open(
        self, profile_dir: Path, *, accept_downloads: bool, proxy: str | None = None
    ) -> BrowserContext:
        """`proxy`: the profile's `PinnedProxy`, which every connection goes through."""
        raise NotImplementedError

    async def new_page(self, context: BrowserContext) -> Page:
        return await context.new_page()

    async def close(self, context: BrowserContext) -> None:
        with contextlib.suppress(PlaywrightError):
            await context.close()

    async def stop(self) -> None:
        async with self._lock:
            if self._pw is not None:
                await self._pw.stop()
                self._pw = None

    def describe(self) -> dict[str, Any]:
        return {"engine": self.name}

    def pointer(self) -> Pointer | None:
        """The desktop's own mouse, where there is one a person's input can go through."""
        return None


class PointerError(Exception):
    """The X server would not do what was asked: the window is gone, or no display."""


X_BUTTONS = {"left": 1, "middle": 2, "right": 3}

PAGE_ANSWER_S = 2.0
"""How long `window_of` waits for the page's title. A page with a JS dialog open
(alert, confirm, beforeunload) answers nothing until it is closed."""

ORIGIN_JS = "[screenX, screenY, outerWidth, outerHeight, innerWidth, innerHeight, devicePixelRatio]"


def screen_point(origin: tuple[float, float, float], x: float, y: float) -> tuple[int, int]:
    """Where viewport point (x, y) is on the X screen, from `window_origin`."""
    left, top, scale = origin
    return round((left + x) * scale), round((top + y) * scale)


class Pointer:
    """The X server's mouse on `display`, through xdotool (XTEST): input a page cannot
    tell from a person's hand on a real mouse, because that is what it is to Chrome.

    Only the pointer goes this way. Keys are sent to the page itself, so a password a
    person types can never land in whichever window happens to be on top."""

    def __init__(self, display: str, executable: str = "xdotool") -> None:
        self._display = display
        self._executable = executable

    async def _run(self, *args: str) -> str:
        proc = await asyncio.create_subprocess_exec(
            self._executable,
            *args,
            stdout=asyncio.subprocess.PIPE,
            stderr=asyncio.subprocess.PIPE,
            env={**os.environ, "DISPLAY": self._display},
        )
        out, err = await proc.communicate()
        if proc.returncode != 0:
            raise PointerError(err.decode(errors="replace").strip() or f"xdotool {args[0]} failed")
        return out.decode(errors="replace").strip()

    async def window_of(self, page: Page) -> int:
        """The X window `page` is in. Call it just after the page was brought to the
        front: it is then the active window. Its title is checked against the page's,
        so a window that came up in between is not taken for it. When something else is
        active — the page's own file chooser, say — the page's window is the one visible
        window with its title, if exactly one has it."""
        try:
            title = await asyncio.wait_for(page.title(), PAGE_ANSWER_S)
        except TimeoutError:
            raise PointerError(
                "the page is not answering; a dialog of its own may be open"
            ) from None
        window = int(await self._run("getactivewindow"))
        name = await self._run("getwindowname", str(window))
        if not title or name.startswith(title):
            return window
        try:
            visible = (await self._run("search", "--onlyvisible", "--name", ".")).split()
        except PointerError:  # xdotool exits 1 when nothing matches
            visible = []
        titled = []
        for candidate in visible:
            with contextlib.suppress(PointerError):
                if (await self._run("getwindowname", candidate)).startswith(title):
                    titled.append(int(candidate))
        if len(titled) == 1:
            return titled[0]
        raise PointerError(f"the active window is {name!r}, not the page {title!r}")

    async def window_origin(self, page: Page) -> tuple[float, float, float]:
        """Where the page's viewport starts on the screen, in CSS pixels, and the device
        scale: the window's place, past the browser's own toolbars above it."""
        sx, sy, ow, oh, iw, ih, scale = await page.evaluate(ORIGIN_JS)
        border = max(0.0, (ow - iw) / 2)
        return sx + border, sy + max(0.0, oh - ih - border), float(scale or 1)

    async def move(self, x: int, y: int) -> None:
        await self._run("mousemove", str(x), str(y))

    async def press(self, window: int, x: int, y: int, button: str) -> None:
        """Bring `window` to the front, then press there: a press is the one input that
        must not land in another bot's window that came up on top."""
        await self._run(
            "windowactivate",
            "--sync",
            str(window),
            "mousemove",
            str(x),
            str(y),
            "mousedown",
            str(X_BUTTONS[button]),
        )

    async def release(self, x: int, y: int, button: str) -> None:
        await self._run("mousemove", str(x), str(y), "mouseup", str(X_BUTTONS[button]))

    async def let_go(self, button: str) -> None:
        await self._run("mouseup", str(X_BUTTONS[button]))

    # --- a bot's hands on the whole screen (`point`) --------------------------------

    async def capture(self, *, quality: int = 70) -> bytes:
        """The whole screen as a JPEG, as a person at it sees it: the page, and the
        browser's own prompts and the system's dialogs over it, which the page cannot
        show (ImageMagick's `import`)."""
        proc = await asyncio.create_subprocess_exec(
            "import",
            "-window",
            "root",
            "-quality",
            str(quality),
            "jpeg:-",
            stdout=asyncio.subprocess.PIPE,
            stderr=asyncio.subprocess.PIPE,
            env={**os.environ, "DISPLAY": self._display},
        )
        out, err = await proc.communicate()
        if proc.returncode != 0 or not out:
            raise PointerError(err.decode(errors="replace").strip() or "could not capture")
        return out

    async def active(self) -> int:
        return int(await self._run("getactivewindow"))

    async def activate(self, window: int) -> None:
        await self._run("windowactivate", "--sync", str(window))

    async def click(self, window: int, x: int, y: int) -> None:
        """Bring `window` up, then a left click at (x, y) on the screen. Whatever sits
        over it there — the window's own dialog, say — is what is clicked."""
        await self.press(window, x, y, "left")
        await asyncio.sleep(0.05)
        await self.release(x, y, "left")

    async def type_text(self, text: str) -> None:
        """Into whatever has the keyboard: the dialog or box the last click focused."""
        await self._run("type", "--delay", "35", "--", text)

    async def key(self, combo: str) -> None:
        await self._run("key", "--", combo)


def proxy_flags(proxy: str | None) -> list[str]:
    """Every connection through `proxy` — loopback too (`<-loopback>`), which Chrome
    would otherwise reach directly, around it."""
    if not proxy:
        return []
    return [f"--proxy-server={proxy}", "--proxy-bypass-list=<-loopback>"]


def playwright_proxy(proxy: str | None) -> dict[str, Any]:
    """The same proxy for Playwright's own requests (`context.request`, which a
    download is fetched with): they are made by Playwright, not by Chrome, and without
    it would connect wherever their own DNS lookup said — past the `PinnedProxy` that
    holds every page to public addresses, so a name that answers a public address to
    the check and a private one to the fetch would reach inside."""
    if not proxy:
        return {}
    return {"proxy": {"server": proxy}}


class PlaywrightChromium(Engine):
    name = "playwright"

    def __init__(self, *, headless: bool = True, executable: str | None = None) -> None:
        super().__init__()
        self._headless = headless
        self._executable = executable

    async def open(
        self, profile_dir: Path, *, accept_downloads: bool, proxy: str | None = None
    ) -> BrowserContext:
        pw = await self._playwright()
        kwargs: dict[str, Any] = {
            "headless": self._headless,
            "viewport": PLAYWRIGHT_VIEWPORT,
            "args": ["--no-first-run", "--no-default-browser-check", *proxy_flags(proxy)],
            "accept_downloads": accept_downloads,
            "env": browser_env(),
            **playwright_proxy(proxy),
        }
        if self._executable:
            kwargs["executable_path"] = self._executable
        return await pw.chromium.launch_persistent_context(str(profile_dir), **kwargs)


class DesktopChrome(Engine):
    name = "desktop"

    # Not one of these is visible to a page. They keep every bot's window painting and
    # its timers running while another window is on top of it — on a person's desktop
    # the window would be in front when it mattered; here several bots work at once.
    # The last one is the exception, by intent: being driven over
    # `--remote-debugging-pipe` makes Chrome report `navigator.webdriver === true` to
    # every page, which Cloudflare and every other bot check reads first — and a page
    # that decides it is talking to a robot shows a challenge instead of itself. It is
    # left off when the browser signs its requests as an agent (`identified`): one that
    # says who it is in a signature does not also pretend not to be automated.
    BASE_FLAGS = (
        "--no-first-run",
        "--no-default-browser-check",
        "--start-maximized",
        "--hide-crash-restore-bubble",
        "--password-store=basic",
        "--disable-backgrounding-occluded-windows",
        "--disable-renderer-backgrounding",
        "--disable-background-timer-throttling",
        "--disable-blink-features=AutomationControlled",
    )

    def __init__(
        self,
        *,
        executable: str = "google-chrome",
        display: str | None = None,
        flags: tuple[str, ...] = (),
        identified: bool = False,
    ) -> None:
        super().__init__()
        self._executable = executable
        self._display = display
        self._flags = flags
        # A browser that signs its requests as an agent (`webbotauth`) says so to pages
        # too: `navigator.webdriver` is left true, as Chrome sets it when it is driven.
        self._base = tuple(
            f
            for f in self.BASE_FLAGS
            if not (identified and f == "--disable-blink-features=AutomationControlled")
        )
        # A window on a display is what the X server's mouse can reach: not a headless
        # Chrome (the tests'), and not without xdotool to drive it.
        screen = display or os.environ.get("DISPLAY")
        xdotool = shutil.which("xdotool")
        headless = any(f.startswith("--headless") for f in flags)
        self._pointer = Pointer(screen, xdotool) if screen and xdotool and not headless else None

    async def open(
        self, profile_dir: Path, *, accept_downloads: bool, proxy: str | None = None
    ) -> BrowserContext:
        pw = await self._playwright()
        _clear_stale_locks(profile_dir)
        env = browser_env(**({"DISPLAY": self._display} if self._display else {}))
        context = await pw.chromium.launch_persistent_context(
            str(profile_dir),
            executable_path=self._executable,
            headless=False,
            no_viewport=True,
            # Exactly these switches and no others: Playwright's defaults are a test
            # harness's (`--enable-automation`, `--disable-extensions`, a fixed colour
            # profile...), and a page can tell.
            ignore_default_args=True,
            args=[
                "--remote-debugging-pipe",
                f"--user-data-dir={profile_dir}",
                *self._base,
                *self._flags,
                *proxy_flags(proxy),
                "about:blank",
            ],
            accept_downloads=accept_downloads,
            env=env,
            **playwright_proxy(proxy),
        )
        return context

    async def new_page(self, context: BrowserContext) -> Page:
        """A new window, not a tab: a background tab is hidden, and a hidden page stops
        painting and throttles its timers — and some sites notice."""
        opener = next((p for p in context.pages if not p.is_closed()), None)
        if opener is None:
            return await context.new_page()
        session = await context.new_cdp_session(opener)
        try:
            async with context.expect_page() as made:
                await session.send("Target.createTarget", {"url": "about:blank", "newWindow": True})
            return await made.value
        finally:
            with contextlib.suppress(PlaywrightError):
                await session.detach()

    def describe(self) -> dict[str, Any]:
        return {"engine": self.name, "display": self._display, "pointer": self._pointer is not None}

    def pointer(self) -> Pointer | None:
        return self._pointer


def _clear_stale_locks(profile_dir: Path) -> None:
    """A container that was stopped hard leaves Chrome's single-instance lock behind,
    naming a host and process that no longer exist; Chrome would refuse the profile.
    Only this engine starts Chrome on a profile, so a lock here is always stale."""
    for name in STALE_LOCKS:
        with contextlib.suppress(FileNotFoundError):
            (profile_dir / name).unlink()


def signature_agent() -> str:
    """The https:// address the browser signs its requests as (`webbotauth`), or "" when
    it does not: `COMPUTER_SIGNATURE_AGENT`, or the runtime's `RUNTIME_SIGNATURE_AGENT`."""
    return (
        os.environ.get("COMPUTER_SIGNATURE_AGENT")
        or os.environ.get("RUNTIME_SIGNATURE_AGENT")
        or ""
    ).strip()


def engine_from_env() -> Engine:
    kind = os.environ.get("COMPUTER_BROWSER", "playwright").strip().lower()
    if kind == "desktop":
        return DesktopChrome(
            executable=os.environ.get("COMPUTER_CHROME_PATH", "google-chrome"),
            display=os.environ.get("DISPLAY"),
            flags=tuple(shlex.split(os.environ.get("COMPUTER_CHROME_FLAGS", ""))),
            identified=bool(signature_agent()),
        )
    if kind != "playwright":
        raise ValueError(f"COMPUTER_BROWSER must be 'desktop' or 'playwright', not {kind!r}")
    return PlaywrightChromium(
        headless=os.environ.get("RUNTIME_COMPUTER_HEADLESS", "true").lower() != "false",
        executable=os.environ.get("COMPUTER_CHROMIUM_PATH") or None,
    )
