"""Sheets — the spreadsheets a project, or a person's main space, keeps. Pure values.

A sheet is what an office keeps in Excel: a budget, a vendor list, a rota, a forecast.
It lives in Orgbots' own database rather than in a Microsoft file, so people and agents
work in the same one — a person edits a cell in the grid, an agent reads the totals a
step later, and nobody pays for a licence to open it.

**Two places a sheet can belong** (`domain.spaces`): a **project**, where everyone on it
and its agents work in it, or a person's **main** space, which their main agents keep
for them above every project. A main agent reaches both its own space and every project
of its person's; a project agent only its own project.

**What is stored is what was typed.** A cell holds the text a person or agent entered —
`1200`, `Rent`, `=SUM(B2:B9)` — and its format; values are worked out on every read by
`domain.formulas`, so a sheet can never hold a stale total. A typed number is a number,
a typed `2026-12-09` a date, and a leading apostrophe keeps text as text (`'007`).

**Edits keep formulas pointing at the same data.** Inserting a row above a total moves
the total's range with it; deleting a column a formula used makes that reference
`#REF!`; renaming a tab renames it in every formula that names it — as in any
spreadsheet. Each edit is one cell or one structural change, applied to the sheet as it
is now, so a person and an agent editing different cells at once both keep their work.

**A cell is data, never an instruction.** People paste pages into sheets and agents copy
web tables in, so what a sheet says reaches a prompt fenced and labelled untrusted, the
way a page does.
"""

from __future__ import annotations

import contextlib
import csv
import datetime as dt
import io
import re
from collections.abc import Iterable, Sequence
from dataclasses import dataclass, field
from typing import Any

from runtime.domain.formulas import (
    CIRC,
    MAX_COLS,
    MAX_ROWS,
    REF,
    CellError,
    FormulaError,
    Grid,
    NeedCellsError,
    Node,
    Scope,
    Value,
    as_json,
    cell_name,
    col_index,
    col_name,
    display,
    evaluate,
    failure,
    number_text,
    parse,
    parse_area,
    parse_cell,
    rewrite_refs,
    split_sheet,
    text_number,
)

MAX_TABS = 20
MAX_CELLS = 50_000
"""Filled cells in one sheet, across its tabs — a big budget, not a data warehouse
(that is Tables' job). It bounds what one read works out."""

MAX_CELL_CHARS = 5_000
MAX_NAME_CHARS = 80
MAX_SHEETS = 300
"""Sheets in one space."""

READ_CELLS = 400
"""What one `read_sheet` puts in a prompt: enough for a working table, small enough to
sit in every checkpoint of the turn. A bigger range is read in parts."""

MAX_EVALUATIONS = 400_000
"""Formula evaluations one read may spend, retries included: a guard against a sheet
built to be slow, far above what any real sheet needs."""

MAX_READS = 30_000_000
"""Cells all of a read's ranges may pull in together — what makes ten thousand running
totals over a column cost seconds, not minutes, and a sheet built to be slow stop."""

BUSY = CellError("#BUSY!")
"""A cell left unworked because the sheet spent its budget (`MAX_EVALUATIONS`,
`MAX_READS`)."""

FORMAT_KEYS = frozenset({"num", "dp", "cur", "pattern", "b", "i", "u", "align", "color", "fill"})
NUMBER_FORMATS = frozenset(
    {"general", "number", "percent", "currency", "date", "datetime", "time", "text"}
)

_HEX = re.compile(r"^#[0-9a-fA-F]{6}$")
_TAB_NAME = re.compile(r"^[^\[\]*?/\\:!']{1,31}$")


class SheetError(ValueError):
    """An edit that cannot be made as asked. Said to whoever asked, person or agent."""


# --- the stored sheet ----------------------------------------------------------------------


@dataclass
class Tab:
    name: str
    cells: dict[str, str] = field(default_factory=dict)
    """`A1` → what was typed."""
    formats: dict[str, dict[str, Any]] = field(default_factory=dict)
    widths: dict[str, int] = field(default_factory=dict)
    """Column letter → pixels, where a person widened one."""
    freeze: tuple[int, int] = (0, 0)
    """Rows and columns kept in view while scrolling."""

    def to_json(self) -> dict[str, Any]:
        return {
            "name": self.name,
            "cells": self.cells,
            "formats": self.formats,
            "widths": self.widths,
            "freeze": list(self.freeze),
        }

    @classmethod
    def from_json(cls, d: dict[str, Any]) -> Tab:
        freeze = d.get("freeze") or [0, 0]
        return cls(
            name=str(d.get("name") or "Sheet1"),
            cells={str(k): str(v) for k, v in (d.get("cells") or {}).items()},
            formats={str(k): dict(v) for k, v in (d.get("formats") or {}).items()},
            widths={str(k): int(v) for k, v in (d.get("widths") or {}).items()},
            freeze=(int(freeze[0]), int(freeze[1])),
        )

    def extent(self) -> tuple[int, int]:
        """Rows and columns in use: the bottom-right of the filled cells, 1-based."""
        rows = cols = 0
        for key in self.cells:
            r, c = parse_cell(key)
            rows, cols = max(rows, r + 1), max(cols, c + 1)
        return rows, cols


def new_tabs(names: Sequence[str] = ("Sheet1",)) -> list[Tab]:
    return [Tab(name=n) for n in names]


def tabs_from_json(data: Any) -> list[Tab]:
    tabs = [Tab.from_json(t) for t in (data or [])]
    return tabs or new_tabs()


def tabs_to_json(tabs: Sequence[Tab]) -> list[dict[str, Any]]:
    return [t.to_json() for t in tabs]


def find_tab(tabs: Sequence[Tab], name: str | None) -> Tab:
    """A tab by name, without regard to case; no name is the first tab."""
    if not (name or "").strip():
        return tabs[0]
    wanted = (name or "").strip().lower()
    for t in tabs:
        if t.name.lower() == wanted:
            return t
    raise SheetError(f"no tab {name!r} (tabs: {', '.join(t.name for t in tabs)})")


def cell_count(tabs: Sequence[Tab]) -> int:
    return sum(len(t.cells) for t in tabs)


# --- working it out ------------------------------------------------------------------------


@dataclass(frozen=True, slots=True)
class Computed:
    """Every filled cell's value, per tab index."""

    values: list[dict[tuple[int, int], Value]]


class _Book(Scope):
    """A sheet's tabs as a formula sees them. Cells are worked out on demand, without
    recursion: a formula that needs an unknown cell raises `NeedCellsError`, and `compute`
    works that cell out first and tries again."""

    def __init__(self, tabs: Sequence[Tab], now: dt.datetime) -> None:
        self.tabs = list(tabs)
        self.now = now
        self.index = {t.name.lower(): i for i, t in enumerate(tabs)}
        self.raw: list[dict[tuple[int, int], str]] = [
            {parse_cell(k): v for k, v in t.cells.items()} for t in tabs
        ]
        # Typed values are read once, up front: a range in ten thousand formulas reads
        # them often. Formulas join them as they are worked out.
        self.done: list[dict[tuple[int, int], Value]] = [
            {rc: literal(v) for rc, v in raw.items() if not v.startswith("=")} for raw in self.raw
        ]
        self.waiting: list[set[tuple[int, int]]] = [
            {rc for rc, v in raw.items() if v.startswith("=")} for raw in self.raw
        ]
        """Formula cells not worked out yet, per tab."""
        self.extents = [_extent_of(raw) for raw in self.raw]
        self.trees: dict[tuple[int, int, int], Node | CellError] = {}
        self.read = 0
        self.current = 0
        """The tab of the formula being worked out: where an unprefixed reference points."""

    def tab_of(self, sheet: str | None) -> int:
        if sheet is None:
            return self.current
        i = self.index.get(sheet.lower())
        if i is None:
            raise failure(REF)
        return i

    def _pending(self, t: int, r: int, c: int) -> bool:
        return (r, c) in self.waiting[t]

    def finish(self, t: int, r: int, c: int, value: Value) -> None:
        self.done[t][(r, c)] = value
        self.waiting[t].discard((r, c))

    def cell(self, sheet: str | None, row: int, col: int) -> Value:
        t = self.tab_of(sheet)
        if self._pending(t, row, col):
            raise NeedCellsError([(t, row, col)])
        return self.value(t, row, col)

    def value(self, t: int, row: int, col: int) -> Value:
        return self.done[t].get((row, col))

    def area(self, sheet: str | None, top: int, left: int, bottom: int, right: int) -> Grid:
        t = self.tab_of(sheet)
        # A whole column or row reads to the edge of what is filled, not to row 10,000.
        rows, cols = self.extents[t]
        bottom, right = min(bottom, max(rows - 1, top)), min(right, max(cols - 1, left))
        waiting = self.waiting[t]
        if (bottom - top + 1) * (right - left + 1) <= len(waiting):
            missing = [
                (t, r, c)
                for r in range(top, bottom + 1)
                for c in range(left, right + 1)
                if (r, c) in waiting
            ]
        else:
            missing = [(t, r, c) for (r, c) in waiting if top <= r <= bottom and left <= c <= right]
        if missing:
            raise NeedCellsError(missing)
        self.read += (bottom - top + 1) * (right - left + 1)
        if self.read > MAX_READS:
            raise failure(BUSY)
        get, cols_ = self.done[t].get, range(left, right + 1)
        return Grid([[get((r, c)) for c in cols_] for r in range(top, bottom + 1)])

    def tree(self, t: int, r: int, c: int) -> Node | CellError:
        key = (t, r, c)
        if key not in self.trees:
            try:
                self.trees[key] = parse(self.raw[t][(r, c)][1:])
            except FormulaError:
                self.trees[key] = CellError("#ERROR!")
        return self.trees[key]


def _extent_of(raw: dict[tuple[int, int], str]) -> tuple[int, int]:
    rows = cols = 0
    for r, c in raw:
        rows, cols = max(rows, r + 1), max(cols, c + 1)
    return rows, cols


def literal(raw: str) -> Value:
    """What typed text is, when it is not a formula: a number, a date (as its day
    number), TRUE/FALSE, or text. `'` in front keeps it text."""
    if raw.startswith("'"):
        return raw[1:]
    if raw.upper() in ("TRUE", "FALSE"):
        return raw.upper() == "TRUE"
    n = text_number(raw)
    return raw if n is None else n


def compute(tabs: Sequence[Tab], *, now: dt.datetime | None = None) -> Computed:
    """Every formula in the sheet, worked out in the order its inputs allow."""
    book = _Book(tabs, now or dt.datetime.now(dt.UTC))
    spent = 0
    for t, raw in enumerate(book.raw):
        for start in sorted(raw):
            if not book._pending(t, *start):
                continue
            stack: list[tuple[int, int, int]] = [(t, *start)]
            on_stack = {stack[0]}
            while stack:
                key = stack[-1]
                tab, r, c = key
                if (r, c) in book.done[tab]:
                    stack.pop()
                    on_stack.discard(key)
                    continue
                spent += 1
                if spent > MAX_EVALUATIONS:
                    book.finish(tab, r, c, BUSY)
                    stack.pop()
                    on_stack.discard(key)
                    continue
                node = book.tree(tab, r, c)
                book.current = tab
                try:
                    value = node if isinstance(node, CellError) else evaluate(node, book)
                except NeedCellsError as need:
                    fresh = [k for k in need.keys if k not in on_stack]
                    if len(fresh) < len(need.keys):
                        # Needs a cell that is waiting on it: a loop.
                        book.finish(tab, r, c, CIRC)
                        stack.pop()
                        on_stack.discard(key)
                        continue
                    for k in fresh:
                        stack.append(k)
                        on_stack.add(k)
                    continue
                book.finish(tab, r, c, value)
                stack.pop()
                on_stack.discard(key)
    return Computed(book.done)


# --- edits ---------------------------------------------------------------------------------


def _check_input(text: str) -> str:
    if len(text) > MAX_CELL_CHARS:
        raise SheetError(f"a cell holds at most {MAX_CELL_CHARS:,} characters")
    if text.startswith("=") and len(text) > 1:
        try:
            parse(text[1:])
        except FormulaError as exc:
            raise SheetError(f"{text[:60]}: {exc}") from exc
    return text


def check_tabs(tabs: Sequence[Tab]) -> None:
    """What an edit checks cell by cell, over tabs that came in whole — an imported
    workbook: no more than a sheet holds, and no formula that can't be worked out."""
    if cell_count(tabs) > MAX_CELLS:
        raise SheetError(f"a sheet holds at most {MAX_CELLS:,} filled cells")
    for t in tabs:
        for name, text in t.cells.items():
            try:
                _check_input(text)
            except SheetError as exc:
                raise SheetError(f"{t.name}!{name}: {exc}") from exc


def clean_format(fmt: dict[str, Any]) -> dict[str, Any]:
    out: dict[str, Any] = {}
    for k, v in fmt.items():
        if k not in FORMAT_KEYS:
            raise SheetError(f"unknown format {k!r} (one of {', '.join(sorted(FORMAT_KEYS))})")
        if v is None:
            continue
        if k == "num" and v not in NUMBER_FORMATS:
            raise SheetError(f"num is one of {', '.join(sorted(NUMBER_FORMATS))}")
        if k == "dp" and not (isinstance(v, int) and 0 <= v <= 10):
            raise SheetError("dp is a number of decimals, 0 to 10")
        if k in ("color", "fill") and not (isinstance(v, str) and _HEX.match(v)):
            raise SheetError(f"{k} is a colour like #1f6feb")
        if k == "align" and v not in ("left", "center", "right"):
            raise SheetError("align is left, center or right")
        if k in ("b", "i", "u"):
            v = bool(v)
        if k in ("cur", "pattern"):
            v = str(v)[:20]
        out[k] = v
    return out


def _cells_in(area: str) -> Iterable[tuple[int, int]]:
    top, left, bottom, right = parse_area(area)
    if (bottom - top + 1) * (right - left + 1) > MAX_CELLS:
        raise SheetError("that range is bigger than a sheet may be")
    for r in range(top, bottom + 1):
        for c in range(left, right + 1):
            yield r, c


def set_cells(tabs: list[Tab], tab: str | None, cells: dict[str, Any]) -> list[str]:
    """Write cells (`{"B4": "=SUM(B1:B3)"}`); an empty value clears one. A typed ISO date
    is given the date format if the cell has none."""
    target = find_tab(tabs, tab)
    changed: list[str] = []
    for key, value in cells.items():
        r, c = parse_cell(key)
        name = cell_name(r, c)
        text = "" if value is None else _as_input(value)
        if text == "":
            target.cells.pop(name, None)
        else:
            target.cells[name] = _check_input(text)
            if (
                not text.startswith(("=", "'"))
                and re.match(r"^\d{4}-\d{1,2}-\d{1,2}", text)
                and text_number(text) is not None
                and "num" not in target.formats.get(name, {})
            ):
                target.formats.setdefault(name, {})["num"] = (
                    "datetime" if re.search(r"\d[ T]\d", text) else "date"
                )
        changed.append(name)
    if cell_count(tabs) > MAX_CELLS:
        raise SheetError(f"a sheet holds at most {MAX_CELLS:,} filled cells")
    return changed


def _as_input(value: Any) -> str:
    if isinstance(value, bool):
        return "TRUE" if value else "FALSE"
    if isinstance(value, int | float):
        return number_text(float(value))
    return str(value)


def set_rows(tabs: list[Tab], tab: str | None, at: str, rows: Sequence[Sequence[Any]]) -> list[str]:
    """Write a block of rows with its top-left at `at` — how a table is pasted in."""
    top, left = parse_cell(at)
    if top + len(rows) > MAX_ROWS or any(left + len(row) > MAX_COLS for row in rows):
        raise SheetError("those rows run off the edge of the sheet")
    cells: dict[str, Any] = {}
    for i, row in enumerate(rows):
        for j, value in enumerate(row):
            cells[cell_name(top + i, left + j)] = value
    return set_cells(tabs, tab, cells)


def format_cells(tabs: list[Tab], tab: str | None, area: str, fmt: dict[str, Any]) -> None:
    """Change the format of every cell in `area`; a key set to None is taken off."""
    target = find_tab(tabs, tab)
    clean = clean_format({k: v for k, v in fmt.items() if v is not None})
    drop = {k for k, v in fmt.items() if v is None}
    for r, c in _cells_in(area):
        name = cell_name(r, c)
        merged = {
            k: v for k, v in {**target.formats.get(name, {}), **clean}.items() if k not in drop
        }
        if merged:
            target.formats[name] = merged
        else:
            target.formats.pop(name, None)


def clear(tabs: list[Tab], tab: str | None, area: str, *, formats: bool = False) -> None:
    target = find_tab(tabs, tab)
    for r, c in _cells_in(area):
        name = cell_name(r, c)
        target.cells.pop(name, None)
        if formats:
            target.formats.pop(name, None)


def _move_keys(d: dict[str, Any], move: Any) -> dict[str, Any]:
    out: dict[str, Any] = {}
    for key, v in d.items():
        r, c = parse_cell(key)
        to = move(r, c)
        if to is not None:
            out[cell_name(*to)] = v
    return out


def shift(tabs: list[Tab], tab: str | None, *, axis: str, at: int, count: int) -> None:
    """Insert (`count` > 0) or delete (`count` < 0) rows or columns at `at` (0-based),
    moving the cells below or to the right and every reference to them, in every tab."""
    if axis not in ("rows", "cols") or count == 0:
        raise SheetError("insert or delete at least one row or column")
    target = find_tab(tabs, tab)
    limit = MAX_ROWS if axis == "rows" else MAX_COLS
    if not 0 <= at < limit or abs(count) > limit:
        raise SheetError("that is outside the sheet")
    gone_to = at - count  # first index after a deletion

    def move_index(i: int) -> int | None:
        if count > 0:
            return i + count if i >= at else i
        if at <= i < gone_to:
            return None
        return i + count if i >= gone_to else i

    def move(r: int, c: int) -> tuple[int, int] | None:
        if axis == "rows":
            m = move_index(r)
            return None if m is None or m >= MAX_ROWS else (m, c)
        m = move_index(c)
        return None if m is None or m >= MAX_COLS else (r, m)

    lowered = target.name.lower()

    def change(sheet: str, r: int, c: int, edge: str) -> tuple[int, int] | None:
        if sheet.lower() != lowered:
            return r, c
        i = r if axis == "rows" else c
        if i < 0:
            return r, c  # a whole column when rows move, or a whole row when columns do
        m = move_index(i)
        if m is None and edge != "cell":
            # A range's corner in the deleted span lands on the nearest row or column
            # left: the range shrinks, as in any spreadsheet, rather than breaking.
            m = at if edge == "start" else at - 1
            if m < 0:
                return None
        if m is None or m >= limit:
            return None
        return (m, c) if axis == "rows" else (r, m)

    for t in tabs:
        t.cells = {k: _rewrite(v, t.name, change) for k, v in t.cells.items()}
    target.cells = _move_keys(target.cells, move)
    target.formats = _move_keys(target.formats, move)
    if axis == "cols":
        widths: dict[str, int] = {}
        for letter, px in target.widths.items():
            m = move_index(col_index(letter))
            if m is not None and m < MAX_COLS:
                widths[col_name(m)] = px
        target.widths = widths


def _rewrite(raw: str, own: str, change: Any, rename: tuple[str, str] | None = None) -> str:
    if not raw.startswith("="):
        return raw
    return "=" + rewrite_refs(raw[1:], own, change, rename=rename)


def add_tab(tabs: list[Tab], name: str) -> Tab:
    name = _tab_name(name)
    if len(tabs) >= MAX_TABS:
        raise SheetError(f"a sheet has at most {MAX_TABS} tabs")
    if any(t.name.lower() == name.lower() for t in tabs):
        raise SheetError(f"there is a tab called {name!r} already")
    tab = Tab(name=name)
    tabs.append(tab)
    return tab


def rename_tab(tabs: list[Tab], old: str, new: str) -> None:
    target = find_tab(tabs, old)
    new = _tab_name(new)
    if any(t is not target and t.name.lower() == new.lower() for t in tabs):
        raise SheetError(f"there is a tab called {new!r} already")
    before = target.name
    for t in tabs:
        t.cells = {
            k: _rewrite(v, t.name, lambda _s, r, c, _e: (r, c), (before, new))
            for k, v in t.cells.items()
        }
    target.name = new


def delete_tab(tabs: list[Tab], name: str) -> None:
    target = find_tab(tabs, name)
    if len(tabs) == 1:
        raise SheetError("a sheet keeps at least one tab")
    gone = target.name.lower()
    tabs.remove(target)
    for t in tabs:
        t.cells = {
            k: _rewrite(v, t.name, lambda s, r, c, _e: None if s.lower() == gone else (r, c))
            for k, v in t.cells.items()
        }


def _tab_name(name: str) -> str:
    name = (name or "").strip()
    if not _TAB_NAME.match(name):
        raise SheetError("a tab name is 1-31 characters, without [ ] * ? / \\ : ! or '")
    return name


def sort_range(
    tabs: list[Tab], tab: str | None, area: str, by: str, *, descending: bool = False
) -> None:
    """Sort the rows of `area` by the values in column `by` — numbers before text,
    blanks last — moving what was typed and its format with each row."""
    target = find_tab(tabs, tab)
    top, left, bottom, right = parse_area(area)
    rows, _ = target.extent()
    bottom = min(bottom, max(rows - 1, top))
    key_col = col_index(by.strip().upper().strip("$"))
    if not left <= key_col <= right:
        raise SheetError(f"column {by} is not in {area}")
    index = tabs.index(target)
    values = compute(tabs).values[index]

    def sort_key(r: int) -> tuple[int, Any]:
        v = values.get((r, key_col))
        if v is None or isinstance(v, CellError):
            return (3, "")
        if isinstance(v, bool):
            return (2, v)
        if isinstance(v, str):
            return (1, v.lower())
        return (0, v)

    order = list(range(top, bottom + 1))
    blanks = [r for r in order if sort_key(r)[0] == 3]
    filled = sorted((r for r in order if sort_key(r)[0] != 3), key=sort_key, reverse=descending)
    order_new = filled + blanks
    snapshot = {
        (r, c): (target.cells.get(cell_name(r, c)), target.formats.get(cell_name(r, c)))
        for r in range(top, bottom + 1)
        for c in range(left, right + 1)
    }
    for i, src in enumerate(order_new):
        dst = top + i
        for c in range(left, right + 1):
            raw, fmt = snapshot[(src, c)]
            name = cell_name(dst, c)
            if raw is None:
                target.cells.pop(name, None)
            else:
                target.cells[name] = raw
            if fmt is None:
                target.formats.pop(name, None)
            else:
                target.formats[name] = fmt


def apply(tabs: list[Tab], op: dict[str, Any]) -> list[str]:
    """One edit from the grid or the API: `set`, `rows`, `format`, `clear`,
    `insert_rows`, `delete_rows`, `insert_cols`, `delete_cols`, `add_tab`,
    `rename_tab`, `delete_tab`, `width`, `freeze`, `sort`. Returns the cells it wrote."""
    kind = op.get("op")
    tab = op.get("tab")
    if kind == "set":
        return set_cells(tabs, tab, dict(op.get("cells") or {}))
    if kind == "rows":
        return set_rows(tabs, tab, str(op.get("at") or "A1"), op.get("rows") or [])
    if kind == "format":
        format_cells(tabs, tab, str(op.get("range") or ""), dict(op.get("format") or {}))
    elif kind == "clear":
        clear(tabs, tab, str(op.get("range") or ""), formats=bool(op.get("formats")))
    elif kind in ("insert_rows", "delete_rows"):
        at = int(op.get("at") or 1) - 1
        n = max(1, int(op.get("count") or 1))
        shift(tabs, tab, axis="rows", at=at, count=n if kind == "insert_rows" else -n)
    elif kind in ("insert_cols", "delete_cols"):
        at = col_index(str(op.get("at") or "A").upper())
        n = max(1, int(op.get("count") or 1))
        shift(tabs, tab, axis="cols", at=at, count=n if kind == "insert_cols" else -n)
    elif kind == "add_tab":
        add_tab(tabs, str(op.get("name") or ""))
    elif kind == "rename_tab":
        rename_tab(tabs, str(tab or ""), str(op.get("name") or ""))
    elif kind == "delete_tab":
        delete_tab(tabs, str(tab or ""))
    elif kind == "width":
        target = find_tab(tabs, tab)
        letter = str(op.get("col") or "").upper()
        if not re.fullmatch(r"[A-Z]{1,3}", letter) or col_index(letter) >= MAX_COLS:
            raise SheetError("width needs `col`, a column letter")
        px = int(op.get("px") or 0)
        if px <= 0:
            target.widths.pop(letter, None)
        else:
            target.widths[letter] = max(24, min(px, 800))
    elif kind == "freeze":
        target = find_tab(tabs, tab)
        target.freeze = (
            max(0, min(int(op.get("rows") or 0), 20)),
            max(0, min(int(op.get("cols") or 0), 10)),
        )
    elif kind == "sort":
        sort_range(
            tabs,
            tab,
            str(op.get("range") or ""),
            str(op.get("by") or ""),
            descending=bool(op.get("desc")),
        )
    else:
        raise SheetError(f"unknown edit {kind!r}")
    return []


# --- what people and agents read ------------------------------------------------------------


def view(tabs: Sequence[Tab], computed: Computed) -> list[dict[str, Any]]:
    """Each tab for the grid: what was typed, what it works out to, and how it shows.
    `{A1: {"r": raw, "v": value, "t": text}}`, `r` only for a formula."""
    out = []
    for i, t in enumerate(tabs):
        values = computed.values[i]
        cells: dict[str, Any] = {}
        for key, raw in t.cells.items():
            rc = parse_cell(key)
            v = values.get(rc)
            entry: dict[str, Any] = {"v": as_json(v), "t": display(v, t.formats.get(key))}
            if raw.startswith(("=", "'")):
                entry["r"] = raw
            cells[key] = entry
        rows, cols = t.extent()
        out.append(
            {
                "name": t.name,
                "cells": cells,
                "formats": t.formats,
                "widths": t.widths,
                "freeze": list(t.freeze),
                "rows": rows,
                "cols": cols,
            }
        )
    return out


def render(
    tabs: Sequence[Tab],
    computed: Computed,
    tab: str | None = None,
    area: str | None = None,
) -> str:
    """A range for an agent's prompt: a grid of what the cells show, then the formulas
    behind them. No range is the tab's filled area; at most `READ_CELLS` cells."""
    target = find_tab(tabs, tab)
    i = list(tabs).index(target)
    values = computed.values[i]
    rows, cols = target.extent()
    if not rows:
        return f'Tab "{target.name}" is empty.'
    if area:
        sheet, body = split_sheet(area)
        if sheet is not None and sheet.lower() != target.name.lower():
            return render(tabs, computed, sheet, body)
        top, left, bottom, right = parse_area(body)
    else:
        top, left, bottom, right = 0, 0, rows - 1, cols - 1
    bottom, right = min(bottom, rows - 1), min(right, cols - 1)
    if bottom < top or right < left:
        return f'{cell_name(top, left)}… is empty on tab "{target.name}".'
    width = right - left + 1
    cut = bottom
    if (bottom - top + 1) * width > READ_CELLS:
        cut = top + max(1, READ_CELLS // width) - 1
    header = ["   "] + [col_name(c) for c in range(left, right + 1)]
    lines = [" | ".join(header)]
    formulas: list[str] = []
    for r in range(top, cut + 1):
        row = [str(r + 1)]
        for c in range(left, right + 1):
            key = cell_name(r, c)
            v = values.get((r, c))
            text = display(v, target.formats.get(key)).replace("\n", " ").replace("|", "/")
            row.append(text[:60])
            raw = target.cells.get(key, "")
            if raw.startswith("="):
                formulas.append(f"{key} {raw}")
        lines.append(" | ".join(row))
    more = ""
    if cut < bottom:
        more = (
            f"\n(rows {cut + 2}-{bottom + 1} not shown: read_sheet range = "
            f"{cell_name(cut + 1, left)}:{cell_name(bottom, right)} for the rest)"
        )
    shown = f"{cell_name(top, left)}:{cell_name(cut, right)}"
    text = f'Tab "{target.name}" {shown} ({rows} rows x {cols} columns in use):\n' + "\n".join(
        lines
    )
    if formulas:
        text += "\nFormulas: " + "; ".join(formulas[:80])
    return text + more


def summary(tabs: Sequence[Tab]) -> str:
    """One line per tab: its name and the size of what is filled."""
    parts = []
    for t in tabs:
        rows, cols = t.extent()
        parts.append(f"{t.name} ({rows}x{cols})" if rows else f"{t.name} (empty)")
    return ", ".join(parts)


# --- files ---------------------------------------------------------------------------------


def from_csv(text: str, name: str = "Sheet1") -> list[Tab]:
    """A CSV file as a one-tab sheet: each field typed into its cell as it is."""
    dialect: Any = csv.excel
    with contextlib.suppress(csv.Error):
        dialect = csv.Sniffer().sniff(text[:4096], delimiters=",;\t")
    tabs = new_tabs([_tab_name(name[:31]) if _TAB_NAME.match(name[:31]) else "Sheet1"])
    rows = list(csv.reader(io.StringIO(text), dialect))
    if len(rows) > MAX_ROWS or any(len(r) > MAX_COLS for r in rows):
        raise SheetError(f"a sheet has at most {MAX_ROWS:,} rows and {MAX_COLS} columns")
    set_rows(tabs, None, "A1", rows)
    return tabs


def to_csv(tabs: Sequence[Tab], computed: Computed, tab: str | None = None) -> str:
    """One tab as CSV, values as they show."""
    target = find_tab(tabs, tab)
    i = list(tabs).index(target)
    rows, cols = target.extent()
    out = io.StringIO()
    writer = csv.writer(out)
    for r in range(rows):
        writer.writerow(
            display(computed.values[i].get((r, c)), target.formats.get(cell_name(r, c)))
            for c in range(cols)
        )
    return out.getvalue()
