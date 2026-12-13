"""Formulas — the spreadsheet language Sheets and the calculator speak. Pure.

One engine for people and agents: a sheet's numbers are worked out here, on the server,
so the grid a person sees, the cells an agent reads and the file that is exported never
disagree. It is the language people already know — `=SUM(B2:B9)`, `=IF(C2>0,"in","out")`,
`=VLOOKUP(A2,Prices!A:B,2,FALSE)` — with the functions offices use day to day: maths,
statistics, text, dates, logic, lookups and loan arithmetic, about 130 of them.

**Excel's rules, where people rely on them.** Precedence (`-2^2` is 4, `&` below `+`),
coercion (an empty cell is 0 in a sum and "" in a join, text in a range is skipped by
SUM but text typed into SUM is read as a number), errors that travel (`#DIV/0!`,
`#VALUE!`, `#REF!`, `#NAME?`, `#N/A`, `#NUM!`) and dates as day numbers counted from
30 December 1899, so a date exported to Excel is the same date there. What it does not
do is spill: a formula has one answer, and the array functions (FILTER, UNIQUE, SORT)
are `#NAME?` rather than half there.

**Order without recursion.** A cell's formula is evaluated once its inputs are known,
found by demand: evaluating a formula that needs a cell not yet worked out stops, puts
that cell (or every unknown cell of a range) on a stack and comes back to it. A column
of ten thousand running totals is a deep chain of cells, and a recursive evaluator would
run out of stack on it; this one does not. A cell that needs itself, through any path,
is `#CIRC!`.
"""

from __future__ import annotations

import calendar
import datetime as dt
import math
import re
import statistics
from collections.abc import Callable, Iterator, Sequence
from dataclasses import dataclass, field
from typing import Any, TypeVar

# --- values ------------------------------------------------------------------------------


@dataclass(frozen=True, slots=True)
class CellError:
    code: str

    def __str__(self) -> str:
        return self.code


DIV0 = CellError("#DIV/0!")
VALUE = CellError("#VALUE!")
REF = CellError("#REF!")
NAME = CellError("#NAME?")
NA = CellError("#N/A")
NUM = CellError("#NUM!")
CIRC = CellError("#CIRC!")
ERRORS = {e.code: e for e in (DIV0, VALUE, REF, NAME, NA, NUM, CIRC, CellError("#NULL!"))}

Value = float | str | bool | CellError | None
"""What a cell holds once worked out: a number, text, TRUE/FALSE, an error, or nothing."""


class FormulaError(ValueError):
    """A formula that cannot be read — a stray bracket, an operator with nothing after it."""


class _RaisedError(Exception):
    """An error value, raised to leave a function early; caught where a value is wanted."""

    def __init__(self, error: CellError) -> None:
        self.error = error


def failure(error: CellError) -> Exception:
    """An error value as an exception, for a `Scope` to raise where a formula reads."""
    return _RaisedError(error)


class NeedCellsError(Exception):
    """Evaluation needs cells that are not worked out yet (`Book.compute`)."""

    def __init__(self, keys: list[tuple[int, int, int]]) -> None:
        self.keys = keys


EPOCH = dt.date(1899, 12, 30)
"""Day 0. Excel counts 1900 as a leap year; starting a day early makes every date from
March 1900 on — every date anyone types — the same number Excel gives it."""

MAX_ROWS = 10_000
MAX_COLS = 200

# --- addresses -----------------------------------------------------------------------------


def col_name(col: int) -> str:
    """0 → A, 25 → Z, 26 → AA."""
    name = ""
    col += 1
    while col:
        col, rem = divmod(col - 1, 26)
        name = chr(65 + rem) + name
    return name


def col_index(name: str) -> int:
    n = 0
    for ch in name.upper():
        n = n * 26 + (ord(ch) - 64)
    return n - 1


_CELL = re.compile(r"^\$?([A-Za-z]{1,3})\$?(\d{1,6})$")


def parse_cell(text: str) -> tuple[int, int]:
    """`B12` → (11, 1): zero-based row and column."""
    m = _CELL.match(text.strip())
    if not m:
        raise FormulaError(f"{text!r} is not a cell (like B12)")
    row, col = int(m.group(2)) - 1, col_index(m.group(1))
    if row < 0 or row >= MAX_ROWS or col >= MAX_COLS:
        raise FormulaError(f"{text} is outside the sheet ({MAX_ROWS} rows, {MAX_COLS} columns)")
    return row, col


def cell_name(row: int, col: int) -> str:
    return f"{col_name(col)}{row + 1}"


def parse_area(text: str) -> tuple[int, int, int, int]:
    """`A1:C9`, `B4` or `A:C` → (top, left, bottom, right), inclusive. A whole column
    runs to the last row a sheet may have; `Tab!` prefixes are the caller's."""
    text = text.strip()
    if ":" not in text:
        r, c = parse_cell(text)
        return r, c, r, c
    a, b = (p.strip() for p in text.split(":", 1))
    if re.fullmatch(r"\$?[A-Za-z]{1,3}", a) and re.fullmatch(r"\$?[A-Za-z]{1,3}", b):
        c1, c2 = col_index(a.strip("$")), col_index(b.strip("$"))
        return 0, min(c1, c2), MAX_ROWS - 1, max(c1, c2)
    r1, c1 = parse_cell(a)
    r2, c2 = parse_cell(b)
    return min(r1, r2), min(c1, c2), max(r1, r2), max(c1, c2)


# --- reading a formula ------------------------------------------------------------------

_SHEET = r"(?:'(?:[^']|'')+'|[A-Za-z_][\w.]*)!"
_TOKEN = re.compile(
    r"""
    (?P<ws>\s+)
  | (?P<str>"(?:[^"]|"")*")
  | (?P<err>\#(?:DIV/0!|VALUE!|REF!|NAME\?|N/A|NUM!|NULL!|CIRC!))
  | (?P<func>[A-Za-z_][\w.]*(?=\s*\())
  | (?P<cols>(?:SHEET)?\$?[A-Za-z]{1,3}:\$?[A-Za-z]{1,3}(?![\w(]))
  | (?P<rows>(?:SHEET)?\$?\d{1,6}:\$?\d{1,6}(?![\w.]))
  | (?P<ref>(?:SHEET)?\$?[A-Za-z]{1,3}\$?\d{1,6}(?![\w(]))
  | (?P<num>(?:\d+\.?\d*|\.\d+)(?:[eE][+-]?\d+)?)
  | (?P<name>[A-Za-z_][\w.]*)
  | (?P<op><>|<=|>=|[-+*/^&=<>%(),:;{}])
    """.replace("SHEET", _SHEET),
    re.VERBOSE,
)


@dataclass(frozen=True, slots=True)
class Token:
    kind: str
    text: str
    start: int
    end: int


def tokenize(src: str) -> list[Token]:
    out: list[Token] = []
    pos = 0
    while pos < len(src):
        m = _TOKEN.match(src, pos)
        if not m:
            raise FormulaError(f"cannot read {src[pos : pos + 12]!r}")
        kind = m.lastgroup or ""
        if kind != "ws":
            out.append(Token(kind, m.group(), m.start(), m.end()))
        pos = m.end()
    return out


def split_sheet(text: str) -> tuple[str | None, str]:
    """`'Q1 sales'!B4` → ("Q1 sales", "B4")."""
    if "!" not in text:
        return None, text
    sheet, rest = text.rsplit("!", 1)
    if sheet.startswith("'"):
        sheet = sheet[1:-1].replace("''", "'")
    return sheet, rest


def quote_sheet(name: str) -> str:
    return name if re.fullmatch(r"[A-Za-z_][\w.]*", name) else "'" + name.replace("'", "''") + "'"


Node = tuple[Any, ...]

_COMPARE = ("=", "<>", "<", ">", "<=", ">=")


class _Parser:
    """Excel's precedence, lowest first: comparison, &, + -, * /, ^, %, unary minus,
    then a range's colon."""

    def __init__(self, tokens: list[Token]) -> None:
        self.t = tokens
        self.i = 0

    def peek(self) -> Token | None:
        return self.t[self.i] if self.i < len(self.t) else None

    def take(self) -> Token:
        tok = self.peek()
        if tok is None:
            raise FormulaError("the formula ends too soon")
        self.i += 1
        return tok

    def expect(self, text: str) -> None:
        tok = self.take()
        if tok.text != text:
            raise FormulaError(f"expected {text!r}, found {tok.text!r}")

    def is_op(self, *ops: str) -> bool:
        tok = self.peek()
        return tok is not None and tok.kind == "op" and tok.text in ops

    def parse(self) -> Node:
        node = self.compare()
        if self.peek() is not None:
            raise FormulaError(f"unexpected {self.peek().text!r}")  # type: ignore[union-attr]
        return node

    def compare(self) -> Node:
        node = self.concat()
        while self.is_op(*_COMPARE):
            op = self.take().text
            node = ("bin", op, node, self.concat())
        return node

    def concat(self) -> Node:
        node = self.additive()
        while self.is_op("&"):
            self.take()
            node = ("bin", "&", node, self.additive())
        return node

    def additive(self) -> Node:
        node = self.term()
        while self.is_op("+", "-"):
            op = self.take().text
            node = ("bin", op, node, self.term())
        return node

    def term(self) -> Node:
        node = self.power()
        while self.is_op("*", "/"):
            op = self.take().text
            node = ("bin", op, node, self.power())
        return node

    def power(self) -> Node:
        node = self.percent()
        while self.is_op("^"):
            self.take()
            node = ("bin", "^", node, self.percent())
        return node

    def percent(self) -> Node:
        node = self.unary()
        while self.is_op("%"):
            self.take()
            node = ("pct", node)
        return node

    def unary(self) -> Node:
        if self.is_op("-", "+"):
            op = self.take().text
            inner = self.unary()
            return ("neg", inner) if op == "-" else ("pos", inner)
        return self.primary()

    def primary(self) -> Node:
        tok = self.take()
        if tok.kind == "num":
            return ("num", float(tok.text))
        if tok.kind == "str":
            return ("str", tok.text[1:-1].replace('""', '"'))
        if tok.kind == "err":
            return ("err", ERRORS[tok.text])
        if tok.kind == "name":
            upper = tok.text.upper()
            if upper in ("TRUE", "FALSE"):
                return ("bool", upper == "TRUE")
            return ("name", upper)
        if tok.kind == "ref":
            sheet, cell = split_sheet(tok.text)
            r, c = parse_cell(cell)
            if self.is_op(":"):
                self.take()
                end = self.take()
                if end.kind != "ref":
                    raise FormulaError(f"a range ends in a cell, not {end.text!r}")
                _, cell2 = split_sheet(end.text)
                r2, c2 = parse_cell(cell2)
                return ("range", sheet, min(r, r2), min(c, c2), max(r, r2), max(c, c2))
            return ("ref", sheet, r, c)
        if tok.kind in ("cols", "rows"):
            sheet, area = split_sheet(tok.text)
            a, b = (p.strip("$") for p in area.split(":"))
            if tok.kind == "cols":
                c1, c2 = col_index(a), col_index(b)
                return ("range", sheet, 0, min(c1, c2), MAX_ROWS - 1, max(c1, c2))
            r1, r2 = int(a) - 1, int(b) - 1
            return ("range", sheet, min(r1, r2), 0, max(r1, r2), MAX_COLS - 1)
        if tok.kind == "func":
            name = tok.text.upper()
            self.expect("(")
            args: list[Node] = []
            if not self.is_op(")"):
                while True:
                    if self.is_op(",", ";"):
                        args.append(("blank",))
                    else:
                        args.append(self.compare())
                    if self.is_op(",", ";"):
                        self.take()
                        if self.is_op(")"):
                            args.append(("blank",))
                        continue
                    break
            self.expect(")")
            return ("call", name, args)
        if tok.kind == "op" and tok.text == "(":
            node = self.compare()
            self.expect(")")
            return node
        if tok.kind == "op" and tok.text == "{":
            rows: list[list[Node]] = [[]]
            while not self.is_op("}"):
                rows[-1].append(self.unary())
                if self.is_op(","):
                    self.take()
                elif self.is_op(";"):
                    self.take()
                    rows.append([])
            self.expect("}")
            return ("array", rows)
        raise FormulaError(f"unexpected {tok.text!r}")


def parse(src: str) -> Node:
    """A formula's text, without its leading `=`, as a tree."""
    tokens = tokenize(src)
    if not tokens:
        raise FormulaError("the formula is empty")
    try:
        return _Parser(tokens).parse()
    except RecursionError as exc:
        raise FormulaError("the formula is nested too deeply") from exc


# --- rewriting references -----------------------------------------------------------------


def rewrite_refs(
    formula: str,
    own_sheet: str,
    change: Callable[[str, int, int, str], tuple[int, int] | None],
    *,
    rename: tuple[str, str] | None = None,
) -> str:
    """The formula with each cell reference passed through `change(sheet, row, col,
    edge)`: the new position, or None for a cell that is gone. `edge` is `start` or `end`
    for a range's corners, `cell` for a lone cell; a whole column has row -1 and a whole
    row column -1. A range whose corners cross after the change is gone too (`#REF!`).
    `rename` = (old, new) renames a tab in references. This is how inserting and
    deleting rows and columns, and renaming tabs, keep formulas on the same data."""
    try:
        tokens = tokenize(formula)
    except FormulaError:
        return formula
    out: list[str] = []
    pos = 0
    i = 0
    while i < len(tokens):
        tok = tokens[i]
        out.append(formula[pos : tok.start])
        pos = tok.end
        i += 1
        if tok.kind not in ("ref", "cols", "rows"):
            out.append(tok.text)
            continue
        sheet, body = split_sheet(tok.text)
        target = sheet if sheet is not None else own_sheet
        if rename and sheet is not None and sheet.lower() == rename[0].lower():
            sheet = rename[1]
        prefix = quote_sheet(sheet) + "!" if sheet is not None else ""
        if tok.kind in ("cols", "rows"):
            a, b = body.split(":")
            corners = []
            for part, edge in ((a, "start"), (b, "end")):
                bare = part.strip("$")
                if tok.kind == "cols":
                    corners.append(change(target, -1, col_index(bare), edge))
                else:
                    corners.append(change(target, int(bare) - 1, -1, edge))
            k = 1 if tok.kind == "cols" else 0
            start_rc, end_rc = corners
            if start_rc is None or end_rc is None or start_rc[k] > end_rc[k]:
                out.append("#REF!")
                continue
            texts = [
                ("$" if part.startswith("$") else "")
                + (col_name(m[1]) if tok.kind == "cols" else str(m[0] + 1))
                for part, m in zip((a, b), (start_rc, end_rc), strict=True)
            ]
            out.append(prefix + ":".join(texts))
            continue
        # A range written cell:cell is two tokens around a colon; move its corners together.
        pair = (
            i + 1 < len(tokens)
            and tokens[i].kind == "op"
            and tokens[i].text == ":"
            and tokens[i + 1].kind == "ref"
        )
        first = _CORNER.match(body)
        assert first is not None
        if not pair:
            moved = change(target, int(first.group(4)) - 1, col_index(first.group(2)), "cell")
            out.append("#REF!" if moved is None else prefix + _corner(first, moved))
            continue
        end_tok = tokens[i + 1]
        _, end_body = split_sheet(end_tok.text)
        second = _CORNER.match(end_body)
        assert second is not None
        a_rc = (int(first.group(4)) - 1, col_index(first.group(2)))
        b_rc = (int(second.group(4)) - 1, col_index(second.group(2)))
        lo = (min(a_rc[0], b_rc[0]), min(a_rc[1], b_rc[1]))
        hi = (max(a_rc[0], b_rc[0]), max(a_rc[1], b_rc[1]))
        m1, m2 = change(target, *lo, "start"), change(target, *hi, "end")
        if m1 is None or m2 is None or m1[0] > m2[0] or m1[1] > m2[1]:
            out.append("#REF!")
        else:
            out.append(prefix + _corner(first, m1) + ":" + _corner(second, m2))
        pos = end_tok.end
        i += 2
    out.append(formula[pos:])
    return "".join(out)


_CORNER = re.compile(r"^(\$?)([A-Za-z]{1,3})(\$?)(\d+)$")


def _corner(m: re.Match[str], rc: tuple[int, int]) -> str:
    return f"{m.group(1)}{col_name(rc[1])}{m.group(3)}{rc[0] + 1}"


# --- coercion ----------------------------------------------------------------------------


def number_text(n: float) -> str:
    """A number as a cell shows it in General format: 15 significant digits, so
    0.1 + 0.2 is 0.3, and no `.0` on a whole number."""
    if n != n or n in (math.inf, -math.inf):
        return "#NUM!"
    if n == int(n) and abs(n) < 1e15:
        return str(int(n))
    text = f"{n:.15g}"
    if "e" in text:
        mant, exp = text.split("e")
        return (
            f"{mant}E{'+' if not exp.startswith('-') else '-'}{exp.lstrip('+-').lstrip('0') or '0'}"
        )
    return text


def to_text(v: Value) -> str:
    if isinstance(v, CellError):
        raise _RaisedError(v)
    if v is None:
        return ""
    if isinstance(v, bool):
        return "TRUE" if v else "FALSE"
    if isinstance(v, float | int):
        return number_text(float(v))
    return v


_NUMBER = re.compile(r"^\s*[-+]?(\d{1,3}(,\d{3})+|\d+)?(\.\d+)?([eE][-+]?\d+)?\s*$")
_ISO_DATE = re.compile(
    r"^\s*(\d{4})-(\d{1,2})-(\d{1,2})(?:[ T](\d{1,2}):(\d{2})(?::(\d{2}))?)?\s*$"
)


def text_number(s: str) -> float | None:
    """Text a person would call a number: `1,200`, `-3.5`, `12%`, `2026-12-09` (a date)."""
    t = s.strip()
    if not t:
        return None
    if t.endswith("%"):
        inner = text_number(t[:-1])
        return None if inner is None else inner / 100
    if _NUMBER.match(t) and any(ch.isdigit() for ch in t):
        try:
            return float(t.replace(",", ""))
        except ValueError:
            return None
    m = _ISO_DATE.match(t)
    if m:
        try:
            day = dt.date(int(m.group(1)), int(m.group(2)), int(m.group(3)))
        except ValueError:
            return None
        frac = (
            int(m.group(4) or 0) * 3600 + int(m.group(5) or 0) * 60 + int(m.group(6) or 0)
        ) / 86400
        return float((day - EPOCH).days) + frac
    return None


def to_number(v: Value) -> float:
    if isinstance(v, CellError):
        raise _RaisedError(v)
    if v is None:
        return 0.0
    if isinstance(v, bool):
        return 1.0 if v else 0.0
    if isinstance(v, float | int):
        return float(v)
    n = text_number(v)
    if n is None:
        raise _RaisedError(VALUE)
    return n


def to_bool(v: Value) -> bool:
    if isinstance(v, CellError):
        raise _RaisedError(v)
    if v is None:
        return False
    if isinstance(v, bool):
        return v
    if isinstance(v, float | int):
        return v != 0
    if v.upper() in ("TRUE", "FALSE"):
        return v.upper() == "TRUE"
    raise _RaisedError(VALUE)


def _rank(v: Value) -> int:
    """Excel's sort order across kinds: numbers, then text, then logicals."""
    if isinstance(v, bool):
        return 2
    if isinstance(v, str):
        return 1
    return 0


def compare(a: Value, b: Value) -> int:
    if isinstance(a, CellError):
        raise _RaisedError(a)
    if isinstance(b, CellError):
        raise _RaisedError(b)
    if a is None:
        a = "" if isinstance(b, str) else (False if isinstance(b, bool) else 0.0)
    if b is None:
        b = "" if isinstance(a, str) else (False if isinstance(a, bool) else 0.0)
    ra, rb = _rank(a), _rank(b)
    if ra != rb:
        return -1 if ra < rb else 1
    if isinstance(a, str):
        sa, sb = a.lower(), str(b).lower()
        return (sa > sb) - (sa < sb)
    # Same rank and not text: both numbers, or both logicals.
    fa, fb = float(a), float(b)
    return (fa > fb) - (fa < fb)


# --- ranges ------------------------------------------------------------------------------


@dataclass(slots=True)
class Grid:
    """A range's values, row by row."""

    rows: list[list[Value]]

    @property
    def height(self) -> int:
        return len(self.rows)

    @property
    def width(self) -> int:
        return len(self.rows[0]) if self.rows else 0

    def flat(self) -> Iterator[Value]:
        for row in self.rows:
            yield from row

    def column(self, i: int) -> list[Value]:
        return [row[i] if i < len(row) else None for row in self.rows]

    def line(self) -> list[Value]:
        """A one-row or one-column range as a list (lookups)."""
        if self.height == 1:
            return list(self.rows[0])
        return self.column(0)


Arg = Value | Grid


class Scope:
    """Where a formula reads cells from. `Book` gives a sheet; the calculator gives none."""

    now: dt.datetime

    def cell(self, sheet: str | None, row: int, col: int) -> Value:
        raise _RaisedError(REF)

    def area(self, sheet: str | None, top: int, left: int, bottom: int, right: int) -> Grid:
        raise _RaisedError(REF)


@dataclass
class Calculator(Scope):
    """The calculator: formulas without cells, plus `pi` and `e` as bare words."""

    now: dt.datetime = field(default_factory=lambda: dt.datetime.now(dt.UTC))


# --- evaluating ---------------------------------------------------------------------------


def evaluate(node: Node, scope: Scope) -> Value:
    """A formula's value. Errors are values; `NeedCellsError` (cells still to be worked out)
    passes through to `Book.compute`."""
    try:
        v = _eval(node, scope)
    except _RaisedError as exc:
        return exc.error
    except (ArithmeticError, ValueError, statistics.StatisticsError):
        return NUM
    except TypeError:
        return VALUE
    if isinstance(v, Grid):
        v = v.rows[0][0] if v.rows and v.rows[0] else None
    if isinstance(v, float) and (v != v or v in (math.inf, -math.inf)):
        return NUM
    return v


def _eval(node: Node, scope: Scope) -> Arg:
    kind = node[0]
    if kind in ("num", "str", "bool"):
        literal: Arg = node[1]
        return literal
    if kind == "err":
        raise _RaisedError(node[1])
    if kind == "blank":
        return None
    if kind == "ref":
        return scope.cell(node[1], node[2], node[3])
    if kind == "range":
        return scope.area(node[1], node[2], node[3], node[4], node[5])
    if kind == "array":
        return Grid([[_value(_eval(n, scope)) for n in row] for row in node[1]])
    if kind == "name":
        if isinstance(scope, Calculator) and node[1] in ("PI", "E"):
            return math.pi if node[1] == "PI" else math.e
        raise _RaisedError(NAME)
    if kind == "neg":
        return -to_number(_value(_eval(node[1], scope)))
    if kind == "pos":
        return _value(_eval(node[1], scope))
    if kind == "pct":
        return to_number(_value(_eval(node[1], scope))) / 100
    if kind == "bin":
        op = node[1]
        a = _value(_eval(node[2], scope))
        b = _value(_eval(node[3], scope))
        if op == "&":
            return to_text(a) + to_text(b)
        if op in _COMPARE:
            c = compare(a, b)
            return {
                "=": c == 0,
                "<>": c != 0,
                "<": c < 0,
                ">": c > 0,
                "<=": c <= 0,
                ">=": c >= 0,
            }[op]
        x, y = to_number(a), to_number(b)
        if op == "+":
            return x + y
        if op == "-":
            return x - y
        if op == "*":
            return x * y
        if op == "/":
            if y == 0:
                raise _RaisedError(DIV0)
            return x / y
        if op == "^":
            if x == 0 and y < 0:
                raise _RaisedError(DIV0)
            if x < 0 and y != int(y):
                raise _RaisedError(NUM)
            return float(x**y)
    if kind == "call":
        fn = FUNCTIONS.get(node[1])
        if fn is None:
            raise _RaisedError(NAME)
        result: Arg
        if fn.lazy:
            result = fn.impl(scope, node[2])
            return result
        args = [_eval(a, scope) for a in node[2]]
        if not fn.min_args <= len(args) <= fn.max_args:
            raise _RaisedError(VALUE)
        result = fn.impl(*args)
        return result
    raise _RaisedError(VALUE)


def _value(v: Arg) -> Value:
    """A range used where one value is wanted: its first cell."""
    if isinstance(v, Grid):
        return v.rows[0][0] if v.rows and v.rows[0] else None
    return v


# --- functions ---------------------------------------------------------------------------


@dataclass(frozen=True, slots=True)
class Function:
    impl: Callable[..., Any]
    min_args: int
    max_args: int
    lazy: bool = False
    """Given the unevaluated arguments: IF and its kind evaluate only the branch taken,
    so `=IF(B2=0,0,A2/B2)` is not #DIV/0!."""


FUNCTIONS: dict[str, Function] = {}

_Impl = TypeVar("_Impl", bound=Callable[..., Any])


def _fn(
    *names: str, min_args: int = 0, max_args: int = 255, lazy: bool = False
) -> Callable[[_Impl], _Impl]:
    """Register a function under `names`; it keeps its own signature for callers here."""

    def register(impl: _Impl) -> _Impl:
        for name in names:
            FUNCTIONS[name] = Function(impl, min_args, max_args, lazy)
        return impl

    return register


def _numbers(args: Sequence[Arg], *, text_in_ranges: bool = False) -> list[float]:
    """Numbers to aggregate: typed arguments are coerced, a range's text and logicals
    are skipped (Excel's SUM), and any error stops the sum."""
    out: list[float] = []
    for a in args:
        if isinstance(a, Grid):
            for row in a.rows:
                for v in row:
                    kind = type(v)
                    if kind is float:
                        out.append(v)  # type: ignore[arg-type]
                    elif kind is CellError:
                        raise _RaisedError(v)  # type: ignore[arg-type]
                    elif kind is str and text_in_ranges:
                        out.append(0.0)
                    elif kind is int:
                        out.append(float(v))  # type: ignore[arg-type]
        elif a is not None:
            out.append(to_number(a))
    return out


def _flat(args: Sequence[Arg]) -> list[Value]:
    out: list[Value] = []
    for a in args:
        if isinstance(a, Grid):
            out.extend(a.flat())
        else:
            out.append(a)
    return out


def _int(v: Arg) -> int:
    return math.floor(to_number(_value(v)) + 1e-9)


# maths


@_fn("SUM")
def _sum(*args: Arg) -> float:
    return math.fsum(_numbers(args))


@_fn("PRODUCT", min_args=1)
def _product(*args: Arg) -> float:
    return math.prod(_numbers(args))


@_fn("AVERAGE", min_args=1)
def _average(*args: Arg) -> float:
    nums = _numbers(args)
    if not nums:
        raise _RaisedError(DIV0)
    return math.fsum(nums) / len(nums)


@_fn("AVERAGEA", min_args=1)
def _averagea(*args: Arg) -> float:
    nums = [_a_number(v) for v in _flat(args) if v is not None]
    if not nums:
        raise _RaisedError(DIV0)
    return math.fsum(nums) / len(nums)


def _a_number(v: Value) -> float:
    if isinstance(v, str):
        return 0.0
    return to_number(v)


@_fn("MIN")
def _min(*args: Arg) -> float:
    nums = _numbers(args)
    return min(nums) if nums else 0.0


@_fn("MAX")
def _max(*args: Arg) -> float:
    nums = _numbers(args)
    return max(nums) if nums else 0.0


@_fn("COUNT")
def _count(*args: Arg) -> float:
    """Numbers in ranges; typed arguments that read as numbers, logicals included."""
    n = 0
    for a in args:
        if isinstance(a, Grid):
            n += sum(1 for v in a.flat() if isinstance(v, float | int) and not isinstance(v, bool))
        elif isinstance(a, bool | float | int):
            n += 1
        elif isinstance(a, str):
            n += text_number(a) is not None
    return float(n)


@_fn("COUNTA")
def _counta(*args: Arg) -> float:
    return float(sum(1 for v in _flat(args) if v is not None and v != ""))


@_fn("COUNTBLANK", min_args=1, max_args=1)
def _countblank(rng: Arg) -> float:
    return float(sum(1 for v in _flat([rng]) if v is None or v == ""))


@_fn("ABS", min_args=1, max_args=1)
def _abs(x: Arg) -> float:
    return abs(to_number(_value(x)))


@_fn("SIGN", min_args=1, max_args=1)
def _sign(x: Arg) -> float:
    n = to_number(_value(x))
    return float((n > 0) - (n < 0))


def _round_half_away(n: float, digits: int) -> float:
    q = 10.0**digits
    scaled = abs(n) * q
    # Nudge past representation error: 2.675 is stored as 2.67499999…
    r = math.floor(scaled + 0.5 + 1e-9)
    return math.copysign(r / q, n)


@_fn("ROUND", min_args=1, max_args=2)
def _round(x: Arg, digits: Arg = 0.0) -> float:
    return _round_half_away(to_number(_value(x)), _int(digits))


@_fn("ROUNDUP", min_args=1, max_args=2)
def _roundup(x: Arg, digits: Arg = 0.0) -> float:
    n, q = to_number(_value(x)), 10.0 ** _int(digits)
    return math.copysign(math.ceil(abs(n) * q - 1e-9) / q, n)


@_fn("ROUNDDOWN", "TRUNC", min_args=1, max_args=2)
def _rounddown(x: Arg, digits: Arg = 0.0) -> float:
    n, q = to_number(_value(x)), 10.0 ** _int(digits)
    return math.copysign(math.floor(abs(n) * q + 1e-9) / q, n)


@_fn("INT", min_args=1, max_args=1)
def _intf(x: Arg) -> float:
    return float(math.floor(to_number(_value(x))))


@_fn("MOD", min_args=2, max_args=2)
def _mod(x: Arg, d: Arg) -> float:
    a, b = to_number(_value(x)), to_number(_value(d))
    if b == 0:
        raise _RaisedError(DIV0)
    return a - b * math.floor(a / b)


@_fn("QUOTIENT", min_args=2, max_args=2)
def _quotient(x: Arg, d: Arg) -> float:
    a, b = to_number(_value(x)), to_number(_value(d))
    if b == 0:
        raise _RaisedError(DIV0)
    return float(math.trunc(a / b))


@_fn("POWER", min_args=2, max_args=2)
def _power(x: Arg, y: Arg) -> float:
    a, b = to_number(_value(x)), to_number(_value(y))
    if a < 0 and b != int(b):
        raise _RaisedError(NUM)
    if a == 0 and b < 0:
        raise _RaisedError(DIV0)
    return float(a**b)


@_fn("SQRT", min_args=1, max_args=1)
def _sqrt(x: Arg) -> float:
    n = to_number(_value(x))
    if n < 0:
        raise _RaisedError(NUM)
    return math.sqrt(n)


def _unary(
    name: str, f: Callable[[float], float], domain: Callable[[float], bool] = lambda _: True
) -> None:
    def impl(x: Arg) -> float:
        n = to_number(_value(x))
        if not domain(n):
            raise _RaisedError(NUM)
        return f(n)

    FUNCTIONS[name] = Function(impl, 1, 1)


_unary("EXP", math.exp)
_unary("LN", math.log, lambda n: n > 0)
_unary("LOG10", math.log10, lambda n: n > 0)
_unary("SIN", math.sin)
_unary("COS", math.cos)
_unary("TAN", math.tan)
_unary("ASIN", math.asin, lambda n: -1 <= n <= 1)
_unary("ACOS", math.acos, lambda n: -1 <= n <= 1)
_unary("ATAN", math.atan)
_unary("SINH", math.sinh)
_unary("COSH", math.cosh)
_unary("TANH", math.tanh)
_unary("RADIANS", math.radians)
_unary("DEGREES", math.degrees)
_unary("FACT", lambda n: float(math.factorial(int(n))), lambda n: 0 <= n <= 170)
_unary("EVEN", lambda n: math.copysign(math.ceil(abs(n) / 2) * 2, n))
_unary("ODD", lambda n: math.copysign(math.ceil((abs(n) - 1) / 2) * 2 + 1, n) if n else 1.0)


@_fn("LOG", min_args=1, max_args=2)
def _log(x: Arg, base: Arg = 10.0) -> float:
    n, b = to_number(_value(x)), to_number(_value(base))
    if n <= 0 or b <= 0 or b == 1:
        raise _RaisedError(NUM)
    return math.log(n, b)


@_fn("ATAN2", min_args=2, max_args=2)
def _atan2(x: Arg, y: Arg) -> float:
    a, b = to_number(_value(x)), to_number(_value(y))
    if a == 0 and b == 0:
        raise _RaisedError(DIV0)
    return math.atan2(b, a)


@_fn("PI", max_args=0)
def _pi() -> float:
    return math.pi


@_fn("CEILING", "CEILING.MATH", min_args=1, max_args=2)
def _ceiling(x: Arg, sig: Arg = 1.0) -> float:
    n, s = to_number(_value(x)), to_number(_value(sig))
    if s == 0:
        return 0.0
    return math.ceil(n / s - 1e-12) * s


@_fn("FLOOR", "FLOOR.MATH", min_args=1, max_args=2)
def _floor(x: Arg, sig: Arg = 1.0) -> float:
    n, s = to_number(_value(x)), to_number(_value(sig))
    if s == 0:
        raise _RaisedError(DIV0)
    return math.floor(n / s + 1e-12) * s


@_fn("MROUND", min_args=2, max_args=2)
def _mround(x: Arg, m: Arg) -> float:
    n, s = to_number(_value(x)), to_number(_value(m))
    if s == 0:
        return 0.0
    if (n > 0) != (s > 0) and n != 0:
        raise _RaisedError(NUM)
    return _round_half_away(n / s, 0) * s


@_fn("GCD", min_args=1)
def _gcd(*args: Arg) -> float:
    return float(math.gcd(*(int(n) for n in _numbers(args))))


@_fn("LCM", min_args=1)
def _lcm(*args: Arg) -> float:
    return float(math.lcm(*(int(n) for n in _numbers(args))))


@_fn("COMBIN", min_args=2, max_args=2)
def _combin(n: Arg, k: Arg) -> float:
    a, b = _int(n), _int(k)
    if a < 0 or b < 0 or b > a:
        raise _RaisedError(NUM)
    return float(math.comb(a, b))


@_fn("SUMSQ")
def _sumsq(*args: Arg) -> float:
    return math.fsum(n * n for n in _numbers(args))


@_fn("SUMPRODUCT", min_args=1)
def _sumproduct(*args: Arg) -> float:
    grids = [a if isinstance(a, Grid) else Grid([[a]]) for a in args]
    size = (grids[0].height, grids[0].width)
    if any((g.height, g.width) != size for g in grids):
        raise _RaisedError(VALUE)
    total = 0.0
    columns = [list(g.flat()) for g in grids]
    for values in zip(*columns, strict=True):
        p = 1.0
        for v in values:
            if isinstance(v, CellError):
                raise _RaisedError(v)
            p *= float(v) if isinstance(v, float | int) and not isinstance(v, bool) else 0.0
        total += p
    return total


# statistics


@_fn("MEDIAN", min_args=1)
def _median(*args: Arg) -> float:
    nums = _numbers(args)
    if not nums:
        raise _RaisedError(NUM)
    return float(statistics.median(nums))


@_fn("MODE", "MODE.SNGL", min_args=1)
def _mode(*args: Arg) -> float:
    nums = _numbers(args)
    counts: dict[float, int] = {}
    for n in nums:
        counts[n] = counts.get(n, 0) + 1
    best = max(counts.values(), default=0)
    if best < 2:
        raise _RaisedError(NA)
    return next(n for n in nums if counts[n] == best)


def _spread(args: Sequence[Arg], f: Callable[[list[float]], float], least: int) -> float:
    nums = _numbers(args)
    if len(nums) < least:
        raise _RaisedError(DIV0)
    return float(f(nums))


FUNCTIONS["STDEV"] = FUNCTIONS["STDEV.S"] = Function(
    lambda *a: _spread(a, statistics.stdev, 2), 1, 255
)
FUNCTIONS["STDEVP"] = FUNCTIONS["STDEV.P"] = Function(
    lambda *a: _spread(a, statistics.pstdev, 1), 1, 255
)
FUNCTIONS["VAR"] = FUNCTIONS["VAR.S"] = Function(
    lambda *a: _spread(a, statistics.variance, 2), 1, 255
)
FUNCTIONS["VARP"] = FUNCTIONS["VAR.P"] = Function(
    lambda *a: _spread(a, statistics.pvariance, 1), 1, 255
)


@_fn("LARGE", min_args=2, max_args=2)
def _large(rng: Arg, k: Arg) -> float:
    nums = sorted(_numbers([rng]), reverse=True)
    i = _int(k)
    if not 1 <= i <= len(nums):
        raise _RaisedError(NUM)
    return nums[i - 1]


@_fn("SMALL", min_args=2, max_args=2)
def _small(rng: Arg, k: Arg) -> float:
    nums = sorted(_numbers([rng]))
    i = _int(k)
    if not 1 <= i <= len(nums):
        raise _RaisedError(NUM)
    return nums[i - 1]


@_fn("RANK", "RANK.EQ", min_args=2, max_args=3)
def _rankf(x: Arg, rng: Arg, order: Arg = 0.0) -> float:
    n = to_number(_value(x))
    nums = _numbers([rng])
    if n not in nums:
        raise _RaisedError(NA)
    asc = to_bool(_value(order))
    return float(1 + sum(1 for m in nums if (m < n if asc else m > n)))


@_fn("PERCENTILE", "PERCENTILE.INC", min_args=2, max_args=2)
def _percentile(rng: Arg, k: Arg) -> float:
    nums = sorted(_numbers([rng]))
    p = to_number(_value(k))
    if not nums or not 0 <= p <= 1:
        raise _RaisedError(NUM)
    pos = p * (len(nums) - 1)
    lo = math.floor(pos)
    hi = min(lo + 1, len(nums) - 1)
    return nums[lo] + (nums[hi] - nums[lo]) * (pos - lo)


@_fn("QUARTILE", "QUARTILE.INC", min_args=2, max_args=2)
def _quartile(rng: Arg, q: Arg) -> float:
    k = _int(q)
    if not 0 <= k <= 4:
        raise _RaisedError(NUM)
    return _percentile(rng, k / 4)


# criteria: COUNTIF and its family

_CRITERION = re.compile(r"^(<=|>=|<>|=|<|>)?(.*)$", re.S)


def _criterion(crit: Value) -> Callable[[Value], bool]:
    if isinstance(crit, CellError):
        raise _RaisedError(crit)
    if not isinstance(crit, str):
        target: Value = crit

        def equal(v: Value) -> bool:
            if isinstance(v, CellError) or v is None:
                return False
            try:
                return compare(v, target) == 0 and _rank(v) == _rank(target)
            except _RaisedError:
                return False

        return equal
    m = _CRITERION.match(crit)
    assert m is not None
    op, rhs = m.group(1) or "=", m.group(2)
    num = text_number(rhs)
    if num is not None or rhs.upper() in ("TRUE", "FALSE"):
        want: Value = num if num is not None else rhs.upper() == "TRUE"

        def numeric(v: Value) -> bool:
            if isinstance(v, CellError) or v is None or _rank(v) != _rank(want):
                return op == "<>"
            c = compare(v, want)
            return {"=": c == 0, "<>": c != 0, "<": c < 0, ">": c > 0, "<=": c <= 0, ">=": c >= 0}[
                op
            ]

        return numeric
    if op in ("=", "<>"):
        pattern = re.compile(
            "^"
            + "".join(
                ".*" if ch == "*" else "." if ch == "?" else re.escape(ch)
                for ch in re.sub(r"~([*?])", r"\1", rhs)
            )
            + "$",
            re.I | re.S,
        )

        def textual(v: Value) -> bool:
            s = "" if v is None else to_text(v) if not isinstance(v, CellError) else None
            hit = s is not None and bool(pattern.match(s))
            if rhs == "" and op == "=":
                hit = v is None or v == ""
            return hit if op == "=" else not hit

        return textual

    def ordered(v: Value) -> bool:
        if not isinstance(v, str):
            return False
        c = compare(v, rhs)
        return {"<": c < 0, ">": c > 0, "<=": c <= 0, ">=": c >= 0}[op]

    return ordered


def _grid(a: Arg) -> Grid:
    return a if isinstance(a, Grid) else Grid([[a]])


def _matches(pairs: Sequence[tuple[Arg, Arg]]) -> list[bool]:
    grids = [(_grid(r), _criterion(_value(c))) for r, c in pairs]
    size = (grids[0][0].height, grids[0][0].width)
    if any((g.height, g.width) != size for g, _ in grids):
        raise _RaisedError(VALUE)
    hits = [True] * (size[0] * size[1])
    for g, test in grids:
        for i, v in enumerate(g.flat()):
            hits[i] = hits[i] and test(v)
    return hits


def _pick(rng: Arg, hits: list[bool]) -> list[float]:
    values = list(_grid(rng).flat())
    if len(values) != len(hits):
        raise _RaisedError(VALUE)
    out: list[float] = []
    for v, hit in zip(values, hits, strict=True):
        if not hit:
            continue
        if isinstance(v, CellError):
            raise _RaisedError(v)
        if isinstance(v, float | int) and not isinstance(v, bool):
            out.append(float(v))
    return out


@_fn("COUNTIF", min_args=2, max_args=2)
def _countif(rng: Arg, crit: Arg) -> float:
    return float(sum(_matches([(rng, crit)])))


@_fn("COUNTIFS", min_args=2)
def _countifs(*args: Arg) -> float:
    if len(args) % 2:
        raise _RaisedError(VALUE)
    return float(sum(_matches(list(zip(args[::2], args[1::2], strict=True)))))


@_fn("SUMIF", min_args=2, max_args=3)
def _sumif(rng: Arg, crit: Arg, sum_rng: Arg | None = None) -> float:
    return math.fsum(_pick(sum_rng if sum_rng is not None else rng, _matches([(rng, crit)])))


@_fn("SUMIFS", min_args=3)
def _sumifs(sum_rng: Arg, *args: Arg) -> float:
    if len(args) % 2:
        raise _RaisedError(VALUE)
    return math.fsum(_pick(sum_rng, _matches(list(zip(args[::2], args[1::2], strict=True)))))


@_fn("AVERAGEIF", min_args=2, max_args=3)
def _averageif(rng: Arg, crit: Arg, avg_rng: Arg | None = None) -> float:
    nums = _pick(avg_rng if avg_rng is not None else rng, _matches([(rng, crit)]))
    if not nums:
        raise _RaisedError(DIV0)
    return math.fsum(nums) / len(nums)


@_fn("AVERAGEIFS", min_args=3)
def _averageifs(avg_rng: Arg, *args: Arg) -> float:
    if len(args) % 2:
        raise _RaisedError(VALUE)
    nums = _pick(avg_rng, _matches(list(zip(args[::2], args[1::2], strict=True))))
    if not nums:
        raise _RaisedError(DIV0)
    return math.fsum(nums) / len(nums)


@_fn("MAXIFS", min_args=3)
def _maxifs(rng: Arg, *args: Arg) -> float:
    nums = _pick(rng, _matches(list(zip(args[::2], args[1::2], strict=True))))
    return max(nums) if nums else 0.0


@_fn("MINIFS", min_args=3)
def _minifs(rng: Arg, *args: Arg) -> float:
    nums = _pick(rng, _matches(list(zip(args[::2], args[1::2], strict=True))))
    return min(nums) if nums else 0.0


# logic


@_fn("IF", min_args=2, max_args=3, lazy=True)
def _if(scope: Scope, args: list[Node]) -> Arg:
    if not 1 <= len(args) <= 3:
        raise _RaisedError(VALUE)
    if to_bool(_value(_eval(args[0], scope))):
        return _eval(args[1], scope) if len(args) > 1 else True
    return _eval(args[2], scope) if len(args) > 2 else False


@_fn("IFS", lazy=True)
def _ifs(scope: Scope, args: list[Node]) -> Arg:
    if not args or len(args) % 2:
        raise _RaisedError(VALUE)
    for cond, then in zip(args[::2], args[1::2], strict=True):
        if to_bool(_value(_eval(cond, scope))):
            return _eval(then, scope)
    raise _RaisedError(NA)


@_fn("IFERROR", lazy=True)
def _iferror(scope: Scope, args: list[Node]) -> Arg:
    if len(args) != 2:
        raise _RaisedError(VALUE)
    v = evaluate(args[0], scope)
    return _eval(args[1], scope) if isinstance(v, CellError) else v


@_fn("IFNA", lazy=True)
def _ifna(scope: Scope, args: list[Node]) -> Arg:
    if len(args) != 2:
        raise _RaisedError(VALUE)
    v = evaluate(args[0], scope)
    return _eval(args[1], scope) if v == NA else v


@_fn("SWITCH", lazy=True)
def _switch(scope: Scope, args: list[Node]) -> Arg:
    if len(args) < 3:
        raise _RaisedError(VALUE)
    subject = _value(_eval(args[0], scope))
    rest = args[1:]
    pairs, default = (rest, None) if len(rest) % 2 == 0 else (rest[:-1], rest[-1])
    for case, then in zip(pairs[::2], pairs[1::2], strict=True):
        if compare(subject, _value(_eval(case, scope))) == 0:
            return _eval(then, scope)
    if default is None:
        raise _RaisedError(NA)
    return _eval(default, scope)


@_fn("AND", min_args=1)
def _and(*args: Arg) -> bool:
    return all(to_bool(v) for v in _flat(args) if v is not None and not isinstance(v, str))


@_fn("OR", min_args=1)
def _or(*args: Arg) -> bool:
    return any(to_bool(v) for v in _flat(args) if v is not None and not isinstance(v, str))


@_fn("XOR", min_args=1)
def _xor(*args: Arg) -> bool:
    return sum(to_bool(v) for v in _flat(args) if v is not None and not isinstance(v, str)) % 2 == 1


@_fn("NOT", min_args=1, max_args=1)
def _not(x: Arg) -> bool:
    return not to_bool(_value(x))


@_fn("TRUE", max_args=0)
def _true() -> bool:
    return True


@_fn("FALSE", max_args=0)
def _false() -> bool:
    return False


@_fn("NA", max_args=0)
def _na() -> Value:
    raise _RaisedError(NA)


@_fn("ISBLANK", min_args=1, max_args=1)
def _isblank(x: Arg) -> bool:
    return _value(x) is None


@_fn("ISNUMBER", min_args=1, max_args=1)
def _isnumber(x: Arg) -> bool:
    v = _value(x)
    return isinstance(v, float | int) and not isinstance(v, bool)


@_fn("ISTEXT", min_args=1, max_args=1)
def _istext(x: Arg) -> bool:
    return isinstance(_value(x), str)


@_fn("ISLOGICAL", min_args=1, max_args=1)
def _islogical(x: Arg) -> bool:
    return isinstance(_value(x), bool)


@_fn("ISEVEN", min_args=1, max_args=1)
def _iseven(x: Arg) -> bool:
    return int(to_number(_value(x))) % 2 == 0


@_fn("ISODD", min_args=1, max_args=1)
def _isodd(x: Arg) -> bool:
    return int(to_number(_value(x))) % 2 == 1


def _error_probe(test: Callable[[Value], bool]) -> Callable[[Scope, list[Node]], bool]:
    def impl(scope: Scope, args: list[Node]) -> bool:
        if len(args) != 1:
            raise _RaisedError(VALUE)
        return test(evaluate(args[0], scope))

    return impl


FUNCTIONS["ISERROR"] = Function(_error_probe(lambda v: isinstance(v, CellError)), 1, 1, True)
FUNCTIONS["ISERR"] = Function(
    _error_probe(lambda v: isinstance(v, CellError) and v != NA), 1, 1, True
)
FUNCTIONS["ISNA"] = Function(_error_probe(lambda v: v == NA), 1, 1, True)


# text


@_fn("LEN", min_args=1, max_args=1)
def _len(x: Arg) -> float:
    return float(len(to_text(_value(x))))


@_fn("LEFT", min_args=1, max_args=2)
def _left(x: Arg, n: Arg = 1.0) -> str:
    k = _int(n)
    if k < 0:
        raise _RaisedError(VALUE)
    return to_text(_value(x))[:k]


@_fn("RIGHT", min_args=1, max_args=2)
def _right(x: Arg, n: Arg = 1.0) -> str:
    k = _int(n)
    if k < 0:
        raise _RaisedError(VALUE)
    s = to_text(_value(x))
    return s[len(s) - k :] if k else ""


@_fn("MID", min_args=3, max_args=3)
def _mid(x: Arg, start: Arg, n: Arg) -> str:
    s, a, k = to_text(_value(x)), _int(start), _int(n)
    if a < 1 or k < 0:
        raise _RaisedError(VALUE)
    return s[a - 1 : a - 1 + k]


@_fn("UPPER", min_args=1, max_args=1)
def _upper(x: Arg) -> str:
    return to_text(_value(x)).upper()


@_fn("LOWER", min_args=1, max_args=1)
def _lower(x: Arg) -> str:
    return to_text(_value(x)).lower()


@_fn("PROPER", min_args=1, max_args=1)
def _proper(x: Arg) -> str:
    return re.sub(r"[A-Za-z]+", lambda m: m.group().capitalize(), to_text(_value(x)))


@_fn("TRIM", min_args=1, max_args=1)
def _trim(x: Arg) -> str:
    return re.sub(r" +", " ", to_text(_value(x)).strip(" "))


@_fn("CLEAN", min_args=1, max_args=1)
def _clean(x: Arg) -> str:
    return "".join(ch for ch in to_text(_value(x)) if ord(ch) >= 32)


@_fn("CONCAT", "CONCATENATE", min_args=1)
def _concat(*args: Arg) -> str:
    return "".join(to_text(v) for v in _flat(args))


@_fn("TEXTJOIN", min_args=3)
def _textjoin(sep: Arg, skip_empty: Arg, *args: Arg) -> str:
    skip = to_bool(_value(skip_empty))
    parts = [to_text(v) for v in _flat(args)]
    return to_text(_value(sep)).join(p for p in parts if p or not skip)


@_fn("REPT", min_args=2, max_args=2)
def _rept(x: Arg, n: Arg) -> str:
    k = _int(n)
    if k < 0 or k * len(to_text(_value(x))) > 32_767:
        raise _RaisedError(VALUE)
    return to_text(_value(x)) * k


@_fn("EXACT", min_args=2, max_args=2)
def _exact(a: Arg, b: Arg) -> bool:
    return to_text(_value(a)) == to_text(_value(b))


def _find(needle: Arg, hay: Arg, start: Arg, *, fold: bool) -> float:
    n, h, s = to_text(_value(needle)), to_text(_value(hay)), _int(start)
    if s < 1 or s > len(h) + 1:
        raise _RaisedError(VALUE)
    if fold:
        pattern = "".join(".*?" if c == "*" else "." if c == "?" else re.escape(c) for c in n)
        m = re.compile(pattern, re.I | re.S).search(h, s - 1)
        i = m.start() if m else -1
    else:
        i = h.find(n, s - 1)
    if i < 0:
        raise _RaisedError(VALUE)
    return float(i + 1)


FUNCTIONS["FIND"] = Function(lambda n, h, s=1.0: _find(n, h, s, fold=False), 2, 3)
FUNCTIONS["SEARCH"] = Function(lambda n, h, s=1.0: _find(n, h, s, fold=True), 2, 3)


@_fn("SUBSTITUTE", min_args=3, max_args=4)
def _substitute(x: Arg, old: Arg, new: Arg, nth: Arg | None = None) -> str:
    s, o, w = to_text(_value(x)), to_text(_value(old)), to_text(_value(new))
    if not o:
        return s
    if nth is None:
        return s.replace(o, w)
    k = _int(nth)
    if k < 1:
        raise _RaisedError(VALUE)
    i = -1
    for _ in range(k):
        i = s.find(o, i + 1)
        if i < 0:
            return s
    return s[:i] + w + s[i + len(o) :]


@_fn("REPLACE", min_args=4, max_args=4)
def _replace(x: Arg, start: Arg, n: Arg, new: Arg) -> str:
    s, a, k = to_text(_value(x)), _int(start), _int(n)
    if a < 1 or k < 0:
        raise _RaisedError(VALUE)
    return s[: a - 1] + to_text(_value(new)) + s[a - 1 + k :]


@_fn("VALUE", "NUMBERVALUE", min_args=1, max_args=1)
def _valuef(x: Arg) -> float:
    return to_number(_value(x))


@_fn("T", min_args=1, max_args=1)
def _t(x: Arg) -> str:
    v = _value(x)
    return v if isinstance(v, str) else ""


@_fn("N", min_args=1, max_args=1)
def _n(x: Arg) -> float:
    v = _value(x)
    if isinstance(v, CellError):
        raise _RaisedError(v)
    return float(v) if isinstance(v, float | int) else 0.0


@_fn("CHAR", min_args=1, max_args=1)
def _char(x: Arg) -> str:
    k = _int(x)
    if not 1 <= k <= 0x10FFFF:
        raise _RaisedError(VALUE)
    return chr(k)


@_fn("CODE", "UNICODE", min_args=1, max_args=1)
def _code(x: Arg) -> float:
    s = to_text(_value(x))
    if not s:
        raise _RaisedError(VALUE)
    return float(ord(s[0]))


@_fn("TEXT", min_args=2, max_args=2)
def _textf(x: Arg, fmt: Arg) -> str:
    v = _value(x)
    pattern = to_text(_value(fmt))
    if isinstance(v, str) and text_number(v) is None:
        return v
    return format_pattern(to_number(v), pattern)


@_fn("FIXED", min_args=1, max_args=3)
def _fixed(x: Arg, dp: Arg = 2.0, no_commas: Arg = False) -> str:
    k = _int(dp)
    n = _round_half_away(to_number(_value(x)), k)
    return f"{n:{'' if to_bool(_value(no_commas)) else ','}.{max(k, 0)}f}"


@_fn("DOLLAR", min_args=1, max_args=2)
def _dollar(x: Arg, dp: Arg = 2.0) -> str:
    return "$" + _fixed(x, dp)


# dates


def to_date(n: float) -> dt.date:
    try:
        return EPOCH + dt.timedelta(days=math.floor(n))
    except OverflowError as exc:
        raise _RaisedError(NUM) from exc


def date_number(d: dt.date) -> float:
    return float((d - EPOCH).days)


def _a_date(x: Arg) -> dt.date:
    n = to_number(_value(x))
    if n < 0:
        raise _RaisedError(NUM)
    return to_date(n)


def _add_months(d: dt.date, months: int) -> dt.date:
    y, m = divmod(d.month - 1 + months, 12)
    year, month = d.year + y, m + 1
    if not 1 <= year <= 9999:
        raise _RaisedError(NUM)
    return dt.date(year, month, min(d.day, calendar.monthrange(year, month)[1]))


@_fn("DATE", min_args=3, max_args=3)
def _date(y: Arg, m: Arg, d: Arg) -> float:
    year, month, day = _int(y), _int(m), _int(d)
    if 0 <= year < 1900:
        year += 1900
    first = _add_months(dt.date(year, 1, 1), month - 1)
    return date_number(first) + day - 1


@_fn("TIME", min_args=3, max_args=3)
def _time(h: Arg, m: Arg, s: Arg) -> float:
    secs = _int(h) * 3600 + _int(m) * 60 + _int(s)
    if secs < 0:
        raise _RaisedError(NUM)
    return (secs % 86400) / 86400


@_fn("DATEVALUE", min_args=1, max_args=1)
def _datevalue(x: Arg) -> float:
    n = text_number(to_text(_value(x)))
    if n is None:
        raise _RaisedError(VALUE)
    return float(math.floor(n))


@_fn("YEAR", min_args=1, max_args=1)
def _year(x: Arg) -> float:
    return float(_a_date(x).year)


@_fn("MONTH", min_args=1, max_args=1)
def _month(x: Arg) -> float:
    return float(_a_date(x).month)


@_fn("DAY", min_args=1, max_args=1)
def _day(x: Arg) -> float:
    return float(_a_date(x).day)


def _clock(x: Arg) -> int:
    n = to_number(_value(x))
    return round((n - math.floor(n)) * 86400) % 86400


FUNCTIONS["HOUR"] = Function(lambda x: float(_clock(x) // 3600), 1, 1)
FUNCTIONS["MINUTE"] = Function(lambda x: float(_clock(x) // 60 % 60), 1, 1)
FUNCTIONS["SECOND"] = Function(lambda x: float(_clock(x) % 60), 1, 1)


@_fn("WEEKDAY", min_args=1, max_args=2)
def _weekday(x: Arg, kind: Arg = 1.0) -> float:
    iso = _a_date(x).isoweekday()  # Monday 1 … Sunday 7
    k = _int(kind)
    if k == 1:
        return float(iso % 7 + 1)
    if k == 2:
        return float(iso)
    if k == 3:
        return float(iso - 1)
    raise _RaisedError(NUM)


@_fn("WEEKNUM", min_args=1, max_args=2)
def _weeknum(x: Arg, kind: Arg = 1.0) -> float:
    """Week 1 is the week with 1 January in it, starting Sunday (1) or Monday (2)."""
    d = _a_date(x)
    start = 6 if _int(kind) == 1 else 0  # Python's weekday of the week's first day
    jan1 = dt.date(d.year, 1, 1)
    offset = (jan1.weekday() - start) % 7
    return float((d.timetuple().tm_yday - 1 + offset) // 7 + 1)


@_fn("ISOWEEKNUM", min_args=1, max_args=1)
def _isoweeknum(x: Arg) -> float:
    return float(_a_date(x).isocalendar()[1])


@_fn("EDATE", min_args=2, max_args=2)
def _edate(x: Arg, months: Arg) -> float:
    return date_number(_add_months(_a_date(x), _int(months)))


@_fn("EOMONTH", min_args=2, max_args=2)
def _eomonth(x: Arg, months: Arg) -> float:
    d = _add_months(_a_date(x).replace(day=1), _int(months))
    return date_number(d.replace(day=calendar.monthrange(d.year, d.month)[1]))


@_fn("DAYS", min_args=2, max_args=2)
def _days(end: Arg, start: Arg) -> float:
    return float(math.floor(to_number(_value(end))) - math.floor(to_number(_value(start))))


@_fn("DATEDIF", min_args=3, max_args=3)
def _datedif(start: Arg, end: Arg, unit: Arg) -> float:
    a, b = _a_date(start), _a_date(end)
    if a > b:
        raise _RaisedError(NUM)
    u = to_text(_value(unit)).upper()
    months = (b.year - a.year) * 12 + b.month - a.month - (b.day < a.day)
    if u == "D":
        return float((b - a).days)
    if u == "M":
        return float(months)
    if u == "Y":
        return float(months // 12)
    if u == "YM":
        return float(months % 12)
    if u == "MD":
        return float((b - _add_months(a, months)).days)
    if u == "YD":
        return float((b - _add_months(a, months // 12 * 12)).days)
    raise _RaisedError(NUM)


def _workday_set(holidays: Arg | None) -> set[dt.date]:
    return {to_date(n) for n in _numbers([holidays])} if holidays is not None else set()


@_fn("NETWORKDAYS", min_args=2, max_args=3)
def _networkdays(start: Arg, end: Arg, holidays: Arg | None = None) -> float:
    a, b = _a_date(start), _a_date(end)
    sign = 1
    if a > b:
        a, b, sign = b, a, -1
    if (b - a).days > 36_600:
        raise _RaisedError(NUM)
    off = _workday_set(holidays)
    days = sum(
        1
        for i in range((b - a).days + 1)
        if (d := a + dt.timedelta(days=i)).weekday() < 5 and d not in off
    )
    return float(sign * days)


@_fn("WORKDAY", min_args=2, max_args=3)
def _workday(start: Arg, n: Arg, holidays: Arg | None = None) -> float:
    d, k = _a_date(start), _int(n)
    if abs(k) > 26_000:
        raise _RaisedError(NUM)
    off = _workday_set(holidays)
    step = 1 if k >= 0 else -1
    while k:
        d += dt.timedelta(days=step)
        if d.weekday() < 5 and d not in off:
            k -= step
    return date_number(d)


def _today_fn(scope: Scope, args: list[Node]) -> float:
    if args:
        raise _RaisedError(VALUE)
    return date_number(scope.now.date())


def _now_fn(scope: Scope, args: list[Node]) -> float:
    if args:
        raise _RaisedError(VALUE)
    t = scope.now
    return date_number(t.date()) + (t.hour * 3600 + t.minute * 60 + t.second) / 86400


FUNCTIONS["TODAY"] = Function(_today_fn, 0, 0, True)
FUNCTIONS["NOW"] = Function(_now_fn, 0, 0, True)


# lookups


@_fn("CHOOSE", min_args=2)
def _choose(i: Arg, *options: Arg) -> Arg:
    k = _int(i)
    if not 1 <= k <= len(options):
        raise _RaisedError(VALUE)
    return options[k - 1]


def _approx(values: list[Value], target: Value, mode: int) -> int:
    """MATCH type 1 (largest ≤ target, data ascending) or -1 (smallest ≥, descending)."""
    best = -1
    for i, v in enumerate(values):
        if v is None or isinstance(v, CellError) or _rank(v) != _rank(target):
            continue
        c = compare(v, target)
        if c == 0:
            return i
        if (mode == 1 and c < 0) or (mode == -1 and c > 0):
            best = i
        else:
            break
    if best < 0:
        raise _RaisedError(NA)
    return best


def _exact_at(values: list[Value], target: Value, *, reverse: bool = False) -> int:
    test = _criterion(target) if isinstance(target, str) else None
    order = range(len(values) - 1, -1, -1) if reverse else range(len(values))
    for i in order:
        v = values[i]
        if test is not None:
            if isinstance(v, str) and test(v):
                return i
        elif (
            v is not None
            and not isinstance(v, CellError)
            and _rank(v) == _rank(target)
            and compare(v, target) == 0
        ):
            return i
    raise _RaisedError(NA)


@_fn("MATCH", min_args=2, max_args=3)
def _match(target: Arg, rng: Arg, kind: Arg = 1.0) -> float:
    t = _value(target)
    if isinstance(t, CellError):
        raise _RaisedError(t)
    values = _grid(rng).line()
    k = _int(kind)
    return float((_exact_at(values, t) if k == 0 else _approx(values, t, 1 if k > 0 else -1)) + 1)


@_fn("VLOOKUP", min_args=3, max_args=4)
def _vlookup(target: Arg, rng: Arg, col: Arg, approx: Arg = True) -> Value:
    g = _grid(rng)
    c = _int(col)
    if c < 1:
        raise _RaisedError(VALUE)
    if c > g.width:
        raise _RaisedError(REF)
    t = _value(target)
    if isinstance(t, CellError):
        raise _RaisedError(t)
    keys = g.column(0)
    i = _approx(keys, t, 1) if to_bool(_value(approx)) else _exact_at(keys, t)
    return g.rows[i][c - 1]


@_fn("HLOOKUP", min_args=3, max_args=4)
def _hlookup(target: Arg, rng: Arg, row: Arg, approx: Arg = True) -> Value:
    g = _grid(rng)
    r = _int(row)
    if r < 1:
        raise _RaisedError(VALUE)
    if r > g.height:
        raise _RaisedError(REF)
    t = _value(target)
    if isinstance(t, CellError):
        raise _RaisedError(t)
    keys = g.rows[0]
    i = _approx(list(keys), t, 1) if to_bool(_value(approx)) else _exact_at(list(keys), t)
    return g.rows[r - 1][i]


@_fn("XLOOKUP", min_args=3, max_args=6)
def _xlookup(
    target: Arg,
    look: Arg,
    ret: Arg,
    missing: Arg | None = None,
    mode: Arg = 0.0,
    search: Arg = 1.0,
) -> Value:
    t = _value(target)
    if isinstance(t, CellError):
        raise _RaisedError(t)
    keys, out = _grid(look).line(), _grid(ret).line()
    if len(keys) != len(out):
        raise _RaisedError(VALUE)
    m, s = _int(mode), _int(search)
    try:
        if m == 0:
            order = range(len(keys) - 1, -1, -1) if s < 0 else range(len(keys))
            i = next(
                (
                    j
                    for j in order
                    if keys[j] is not None
                    and not isinstance(keys[j], CellError)
                    and _rank(keys[j]) == _rank(t)
                    and compare(keys[j], t) == 0
                ),
                -1,
            )
            if i < 0:
                raise _RaisedError(NA)
        elif m == 2:
            i = _exact_at(keys, t, reverse=s < 0)
        else:
            # -1: exact or next smaller; 1: exact or next larger. Any order.
            best: int | None = None
            for j, v in enumerate(keys):
                if v is None or isinstance(v, CellError) or _rank(v) != _rank(t):
                    continue
                c = compare(v, t)
                if c == 0:
                    best = j
                    break
                if (m < 0 and c < 0 and (best is None or compare(v, keys[best]) > 0)) or (
                    m > 0 and c > 0 and (best is None or compare(v, keys[best]) < 0)
                ):
                    best = j
            if best is None:
                raise _RaisedError(NA)
            i = best
    except _RaisedError as exc:
        if exc.error == NA and missing is not None:
            return _value(missing)
        raise
    return out[i]


@_fn("INDEX", min_args=2, max_args=3)
def _index(rng: Arg, row: Arg, col: Arg | None = None) -> Value:
    g = _grid(rng)
    r = _int(row)
    c = _int(col) if col is not None else 0
    if g.height == 1 and col is None:
        r, c = 1, r
    if r < 0 or c < 0 or r > g.height or c > g.width:
        raise _RaisedError(REF)
    return g.rows[max(r, 1) - 1][max(c, 1) - 1]


@_fn("ROWS", min_args=1, max_args=1)
def _rows(rng: Arg) -> float:
    return float(_grid(rng).height)


@_fn("COLUMNS", min_args=1, max_args=1)
def _columns(rng: Arg) -> float:
    return float(_grid(rng).width)


def _row_fn(scope: Scope, args: list[Node]) -> float:
    if len(args) == 1 and args[0][0] in ("ref", "range"):
        return float(args[0][2] + 1)
    raise _RaisedError(VALUE)


def _col_fn(scope: Scope, args: list[Node]) -> float:
    if len(args) == 1 and args[0][0] in ("ref", "range"):
        return float(args[0][3] + 1)
    raise _RaisedError(VALUE)


FUNCTIONS["ROW"] = Function(_row_fn, 1, 1, True)
FUNCTIONS["COLUMN"] = Function(_col_fn, 1, 1, True)


# money


def _flag(x: Arg | None) -> int:
    return 1 if x is not None and to_bool(_value(x)) else 0


@_fn("PMT", min_args=3, max_args=5)
def _pmt(rate: Arg, nper: Arg, pv: Arg, fv: Arg = 0.0, kind: Arg | None = None) -> float:
    r, n, p, f = (to_number(_value(a)) for a in (rate, nper, pv, fv))
    t = _flag(kind)
    if n == 0:
        raise _RaisedError(NUM)
    if r == 0:
        return -(p + f) / n
    q: float = (1 + r) ** n
    return -(r * (p * q + f)) / ((1 + r * t) * (q - 1))


@_fn("FV", min_args=3, max_args=5)
def _fv(rate: Arg, nper: Arg, pmt: Arg, pv: Arg = 0.0, kind: Arg | None = None) -> float:
    r, n, m, p = (to_number(_value(a)) for a in (rate, nper, pmt, pv))
    t = _flag(kind)
    if r == 0:
        return -(p + m * n)
    q: float = (1 + r) ** n
    return -(p * q + m * (1 + r * t) * (q - 1) / r)


@_fn("PV", min_args=3, max_args=5)
def _pv(rate: Arg, nper: Arg, pmt: Arg, fv: Arg = 0.0, kind: Arg | None = None) -> float:
    r, n, m, f = (to_number(_value(a)) for a in (rate, nper, pmt, fv))
    t = _flag(kind)
    if r == 0:
        return -(f + m * n)
    q: float = (1 + r) ** n
    return -(f + m * (1 + r * t) * (q - 1) / r) / q


@_fn("NPER", min_args=3, max_args=5)
def _nper(rate: Arg, pmt: Arg, pv: Arg, fv: Arg = 0.0, kind: Arg | None = None) -> float:
    r, m, p, f = (to_number(_value(a)) for a in (rate, pmt, pv, fv))
    t = _flag(kind)
    if r == 0:
        if m == 0:
            raise _RaisedError(NUM)
        return -(p + f) / m
    a = m * (1 + r * t) / r
    if (a - f) / (a + p) <= 0:
        raise _RaisedError(NUM)
    return math.log((a - f) / (a + p)) / math.log(1 + r)


@_fn("NPV", min_args=2)
def _npv(rate: Arg, *flows: Arg) -> float:
    r = to_number(_value(rate))
    if r == -1:
        raise _RaisedError(DIV0)
    return math.fsum(v / (1 + r) ** (i + 1) for i, v in enumerate(_numbers(flows)))


@_fn("IRR", min_args=1, max_args=2)
def _irr(flows: Arg, guess: Arg = 0.1) -> float:
    cash = _numbers([flows])
    if not (any(c > 0 for c in cash) and any(c < 0 for c in cash)):
        raise _RaisedError(NUM)
    r = to_number(_value(guess))
    for _ in range(100):
        f = math.fsum(c / (1 + r) ** i for i, c in enumerate(cash))
        d = math.fsum(-i * c / (1 + r) ** (i + 1) for i, c in enumerate(cash))
        if d == 0:
            break
        step = f / d
        r -= step
        if r <= -1:
            raise _RaisedError(NUM)
        if abs(step) < 1e-10:
            return r
    raise _RaisedError(NUM)


@_fn("RATE", min_args=3, max_args=6)
def _rate(
    nper: Arg, pmt: Arg, pv: Arg, fv: Arg = 0.0, kind: Arg | None = None, guess: Arg = 0.1
) -> float:
    n, m, p, f = (to_number(_value(a)) for a in (nper, pmt, pv, fv))
    t = _flag(kind)
    r = to_number(_value(guess))

    def g(x: float) -> float:
        if abs(x) < 1e-12:
            return p + m * n + f
        q: float = (1 + x) ** n
        return p * q + m * (1 + x * t) * (q - 1) / x + f

    for _ in range(100):
        h = 1e-7
        d = (g(r + h) - g(r - h)) / (2 * h)
        if d == 0:
            break
        step = g(r) / d
        r -= step
        if r <= -1:
            raise _RaisedError(NUM)
        if abs(step) < 1e-10:
            return r
    raise _RaisedError(NUM)


# units: CONVERT, for the calculator as much as for sheets

_UNITS: dict[str, tuple[str, float]] = {}


def _units(kind: str, table: dict[str, float]) -> None:
    for name, factor in table.items():
        _UNITS[name] = (kind, factor)


_units(
    "length",
    {
        "m": 1,
        "km": 1e3,
        "cm": 1e-2,
        "mm": 1e-3,
        "um": 1e-6,
        "nm": 1e-9,
        "mi": 1609.344,
        "yd": 0.9144,
        "ft": 0.3048,
        "in": 0.0254,
        "Nmi": 1852,
        "ly": 9.4607304725808e15,
    },
)
_units(
    "mass",
    {
        "g": 1,
        "kg": 1e3,
        "mg": 1e-3,
        "t": 1e6,
        "lbm": 453.59237,
        "ozm": 28.349523125,
        "stone": 6350.29318,
    },
)
_units(
    "time",
    {
        "sec": 1,
        "s": 1,
        "min": 60,
        "mn": 60,
        "hr": 3600,
        "day": 86400,
        "d": 86400,
        "wk": 604800,
        "yr": 31557600,
    },
)
_units(
    "volume",
    {
        "l": 1,
        "L": 1,
        "lt": 1,
        "ml": 1e-3,
        "mL": 1e-3,
        "m3": 1e3,
        "gal": 3.785411784,
        "qt": 0.946352946,
        "pt": 0.473176473,
        "cup": 0.2365882365,
        "oz": 0.0295735295625,
        "tbs": 0.01478676478125,
        "tsp": 0.00492892159375,
        "uk_gal": 4.54609,
    },
)
_units(
    "area",
    {
        "m2": 1,
        "km2": 1e6,
        "cm2": 1e-4,
        "ha": 1e4,
        "ar": 100,
        "mi2": 2589988.110336,
        "ft2": 0.09290304,
        "in2": 0.00064516,
        "yd2": 0.83612736,
        "uk_acre": 4046.8564224,
        "acre": 4046.8564224,
    },
)
_units(
    "speed",
    {
        "m/s": 1,
        "m/sec": 1,
        "km/h": 1 / 3.6,
        "kph": 1 / 3.6,
        "mph": 0.44704,
        "kn": 1852 / 3600,
        "admkn": 0.514773333,
    },
)
_units(
    "energy",
    {
        "J": 1,
        "kJ": 1e3,
        "cal": 4.1868,
        "kcal": 4186.8,
        "Wh": 3600,
        "kWh": 3.6e6,
        "eV": 1.602176634e-19,
        "BTU": 1055.05585262,
    },
)
_units("power", {"W": 1, "kW": 1e3, "MW": 1e6, "HP": 745.69987158227, "h": 745.69987158227})
_units(
    "pressure",
    {"Pa": 1, "kPa": 1e3, "bar": 1e5, "atm": 101325, "psi": 6894.757293168, "mmHg": 133.322387415},
)
_units(
    "data",
    {
        "bit": 1,
        "byte": 8,
        "B": 8,
        "kB": 8e3,
        "MB": 8e6,
        "GB": 8e9,
        "TB": 8e12,
        "KiB": 8 * 1024,
        "MiB": 8 * 1024**2,
        "GiB": 8 * 1024**3,
        "TiB": 8 * 1024**4,
    },
)

_TEMPERATURE = {"C", "cel", "F", "fah", "K", "kel"}


def _to_kelvin(n: float, unit: str) -> float:
    if unit in ("C", "cel"):
        return n + 273.15
    if unit in ("F", "fah"):
        return (n - 32) * 5 / 9 + 273.15
    return n


def _from_kelvin(k: float, unit: str) -> float:
    if unit in ("C", "cel"):
        return k - 273.15
    if unit in ("F", "fah"):
        return (k - 273.15) * 9 / 5 + 32
    return k


@_fn("CONVERT", min_args=3, max_args=3)
def _convert(x: Arg, src: Arg, dst: Arg) -> float:
    n, a, b = to_number(_value(x)), to_text(_value(src)), to_text(_value(dst))
    if a in _TEMPERATURE and b in _TEMPERATURE:
        return _from_kelvin(_to_kelvin(n, a), b)
    if a not in _UNITS or b not in _UNITS or _UNITS[a][0] != _UNITS[b][0]:
        raise _RaisedError(NA)
    return n * _UNITS[a][1] / _UNITS[b][1]


UNITS_BY_KIND: dict[str, list[str]] = {"temperature": ["C", "F", "K"]}
"""The units CONVERT knows, by what they measure — the calculator's converter lists."""
for _name, (_kind, _) in _UNITS.items():
    UNITS_BY_KIND.setdefault(_kind, []).append(_name)

# --- display ------------------------------------------------------------------------------

_DATE_TOKENS = re.compile(r"yyyy|yy|mmmm|mmm|mm|m|dddd|ddd|dd|d|hh|h|ss|s|AM/PM", re.I)


def format_pattern(n: float, pattern: str) -> str:
    """TEXT()'s patterns, the common ones: `0.00`, `#,##0`, `0%`, `yyyy-mm-dd`, `dd mmm`."""
    if re.search(r"[ymdhs]", pattern, re.I) and not re.fullmatch(r"[#0,.%]+", pattern):
        return _format_date(n, pattern)
    percent = pattern.endswith("%")
    core = pattern.rstrip("%")
    if percent:
        n *= 100
    dp = len(core.split(".", 1)[1]) if "." in core else 0
    comma = "," in core
    text = f"{_round_half_away(n, dp):{',' if comma else ''}.{dp}f}"
    return text + ("%" if percent else "")


def _format_date(n: float, pattern: str) -> str:
    d = to_date(n)
    secs = round((n - math.floor(n)) * 86400) % 86400
    h, mi, s = secs // 3600, secs // 60 % 60, secs % 60
    twelve = "AM/PM" in pattern.upper()
    # `m` after an hour is minutes, not the month.
    out: list[str] = []
    pos = 0
    last = ""
    for m in _DATE_TOKENS.finditer(pattern):
        out.append(pattern[pos : m.start()])
        pos = m.end()
        tok = m.group()
        low = tok.lower()
        if low in ("m", "mm") and last in ("h", "hh"):
            out.append(f"{mi:02d}" if low == "mm" else str(mi))
        elif low == "yyyy":
            out.append(f"{d.year:04d}")
        elif low == "yy":
            out.append(f"{d.year % 100:02d}")
        elif low == "mmmm":
            out.append(calendar.month_name[d.month])
        elif low == "mmm":
            out.append(calendar.month_abbr[d.month])
        elif low == "mm":
            out.append(f"{d.month:02d}")
        elif low == "m":
            out.append(str(d.month))
        elif low == "dddd":
            out.append(calendar.day_name[d.weekday()])
        elif low == "ddd":
            out.append(calendar.day_abbr[d.weekday()])
        elif low == "dd":
            out.append(f"{d.day:02d}")
        elif low == "d":
            out.append(str(d.day))
        elif low in ("hh", "h"):
            hour = (h % 12 or 12) if twelve else h
            out.append(f"{hour:02d}" if low == "hh" else str(hour))
        elif low in ("ss", "s"):
            out.append(f"{s:02d}" if low == "ss" else str(s))
        elif low == "am/pm":
            out.append("AM" if h < 12 else "PM")
        last = low
    out.append(pattern[pos:])
    return "".join(out)


def display(v: Value, fmt: dict[str, Any] | None = None) -> str:
    """A worked-out value as its cell shows it, in the cell's number format (`num`:
    `number`, `percent`, `currency`, `date`, `datetime`, `time`; `dp` decimals; `cur`
    the currency sign)."""
    if v is None:
        return ""
    if isinstance(v, CellError):
        return v.code
    if isinstance(v, bool):
        return "TRUE" if v else "FALSE"
    if isinstance(v, str):
        return v
    fmt = fmt or {}
    kind = fmt.get("num") or "general"
    dp = fmt.get("dp")
    try:
        if kind == "number":
            return format_pattern(
                v, "#,##0" + ("." + "0" * int(dp) if dp else "") if dp is not None else "#,##0.00"
            )
        if kind == "percent":
            return format_pattern(v, "0" + ("." + "0" * int(dp) if dp else "") + "%")
        if kind == "currency":
            sign = str(fmt.get("cur") or "₹")
            places = 2 if dp is None else int(dp)
            body = format_pattern(abs(v), "#,##0" + ("." + "0" * places if places else ""))
            return ("-" if v < 0 else "") + sign + body
        if kind == "date":
            return _format_date(v, str(fmt.get("pattern") or "yyyy-mm-dd"))
        if kind == "datetime":
            return _format_date(v, "yyyy-mm-dd hh:mm")
        if kind == "time":
            return _format_date(v, "hh:mm")
    except (_RaisedError, OverflowError, ValueError):
        return "#NUM!"
    if dp is not None:
        return format_pattern(v, "0" + ("." + "0" * int(dp) if int(dp) else ""))
    return number_text(v)


def as_json(v: Value) -> Any:
    """A worked-out value for the API: errors as their code."""
    if isinstance(v, CellError):
        return {"error": v.code}
    return v


def calculate(expression: str, *, now: dt.datetime | None = None) -> tuple[Value, str]:
    """The calculator: an expression in the formula language — `12*(3+4)`,
    `PMT(8%/12,60,-500000)`, `CONVERT(5,"mi","km")`, `sqrt(2)`, `15% * 2400` — and its
    answer as shown. The multiplication, division and minus signs people paste in are read
    as the operators they are."""
    src = expression.strip().lstrip("=")
    src = (
        src.replace("\u00d7", "*").replace("\u00f7", "/").replace("\u2212", "-").replace("**", "^")
    )
    if not src:
        raise FormulaError("nothing to work out")
    node = parse(src)
    value = evaluate(node, Calculator(now=now or dt.datetime.now(dt.UTC)))
    return value, display(value)
