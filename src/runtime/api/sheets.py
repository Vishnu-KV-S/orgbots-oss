"""`/v1/sheets` — spreadsheets in a project or a person's main space — and `/v1/calc`.

A sheet belongs to a project (`project_id`) or, without one, to the signed-in person's
main space (`domain.sheets`, `org.spaces`). The grid reads a sheet whole, with every
value worked out and shown in its format (`GET /v1/sheets/{id}`), and sends edits as a
list of small operations (`POST /v1/sheets/{id}/edits`): a cell, a format, a row
inserted. Each list is applied under the sheet's lock to the sheet as it is then, so a
person and an agent editing at once both keep their work; an open grid asks for
`/version` to notice the other's.

Files move both ways: `.xlsx` with formulas, or `.csv`, in (`/import`, base64 JSON like
every upload here) and out (`/export`). The calculator is the same formula language
without cells (`domain.formulas.calculate`).
"""

from __future__ import annotations

import base64
import binascii
import datetime as dt
import io
import re
import zipfile
from typing import Any, Literal
from uuid import UUID
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

from fastapi import APIRouter, HTTPException, Query, Request, Response, status
from pydantic import BaseModel, Field

from runtime.api.bots import _organization, _uow, audit
from runtime.api.identity import current_member
from runtime.api.projects import _project_or_404
from runtime.domain.formulas import (
    MAX_COLS,
    MAX_ROWS,
    UNITS_BY_KIND,
    FormulaError,
    as_json,
    calculate,
    cell_name,
    col_name,
    parse,
    parse_cell,
    text_number,
)
from runtime.domain.sheets import MAX_CELL_CHARS, MAX_CELLS, SheetError, Tab, from_csv, to_csv, view
from runtime.org.sheets import SheetService
from runtime.org.spaces import Space
from runtime.persistence.repositories.sheets import SheetRow

router = APIRouter(prefix="/v1/sheets", tags=["sheets"])
calc_router = APIRouter(prefix="/v1/calc", tags=["sheets"])

MAX_IMPORT_CHARS = 14 * 1024 * 1024
"""About 10 MB of file, base64."""
MAX_EDITS = 500


class NewSheet(BaseModel):
    name: str = Field(min_length=1, max_length=80)
    project_id: UUID | None = None
    """None: the signed-in person's main space."""


class Edits(BaseModel):
    ops: list[dict[str, Any]] = Field(min_length=1, max_length=MAX_EDITS)
    """`domain.sheets.apply`'s operations, in order, all or none."""


class SheetPatch(BaseModel):
    name: str = Field(min_length=1, max_length=80)


class ImportBody(BaseModel):
    name: str = Field(min_length=1, max_length=200)
    """The file's name; its extension says what it is, its stem names the sheet."""
    data: str = Field(max_length=MAX_IMPORT_CHARS, repr=False)
    project_id: UUID | None = None
    sheet_id: UUID | None = None
    """Replace this sheet's tabs instead of making a new sheet."""


class CalcBody(BaseModel):
    expression: str = Field(min_length=1, max_length=2_000)
    tz: str | None = Field(default=None, max_length=64)


def _service(request: Request) -> SheetService:
    service = getattr(request.app.state, "sheets", None)
    if service is None:
        service = SheetService(_uow(request))
        request.app.state.sheets = service
    return service


async def _by(request: Request) -> str:
    member = await current_member(request)
    return member.shown if member is not None else "the person"


async def _space(request: Request, project_id: UUID | None) -> Space:
    """A project the caller may open, or their own main space."""
    if project_id is not None:
        project = await _project_or_404(request, project_id)
        return Space(project.id, project.owner_member_id, project.name)
    member = await current_member(request)
    return Space(None, member.id if member is not None else None, "main")


async def _sheet_or_404(request: Request, sheet_id: UUID) -> SheetRow:
    org = await _organization(request)
    row = await _service(request).get(sheet_id)
    if row is None or row.organization_id != org:
        raise HTTPException(status_code=404, detail=f"no sheet {sheet_id}")
    if row.project_id is not None:
        await _project_or_404(request, row.project_id)
    else:
        member = await current_member(request)
        if member is not None and row.owner_member_id not in (None, member.id):
            raise HTTPException(status_code=404, detail=f"no sheet {sheet_id}")
    return row


def _now(tz: str | None) -> dt.datetime:
    """Now where the person is, so TODAY() is their today."""
    try:
        return dt.datetime.now(ZoneInfo(tz)) if tz else dt.datetime.now(dt.UTC)
    except (ZoneInfoNotFoundError, ValueError):
        return dt.datetime.now(dt.UTC)


def _brief(row: SheetRow) -> dict[str, Any]:
    return {
        "id": str(row.id),
        "name": row.name,
        "project_id": str(row.project_id) if row.project_id else None,
        "tabs": [str(t.get("name") or "") for t in row.tabs],
        "version": row.version,
        "created_by": row.created_by,
        "updated_by": row.updated_by,
        "created_at": row.created_at.isoformat(),
        "updated_at": row.updated_at.isoformat(),
    }


def _full(row: SheetRow, tz: str | None = None) -> dict[str, Any]:
    opened = SheetService.open(row, now=_now(tz))
    return {**_brief(row), "tabs": view(opened.tabs, opened.computed)}


def _refused(exc: Exception) -> HTTPException:
    return HTTPException(status_code=422, detail=str(exc))


@router.get("")
async def list_sheets(request: Request, project_id: UUID | None = None) -> dict[str, Any]:
    org = await _organization(request)
    space = await _space(request, project_id)
    rows = await _service(request).in_space(org, space)
    return {
        "space": {
            "project_id": str(space.project_id) if space.project_id else None,
            "label": space.label,
        },
        "sheets": [_brief(r) for r in rows],
    }


@router.post("", status_code=status.HTTP_201_CREATED)
async def create_sheet(body: NewSheet, request: Request) -> dict[str, Any]:
    org = await _organization(request)
    space = await _space(request, body.project_id)
    try:
        row = await _service(request).create(org, space, name=body.name, by=await _by(request))
    except SheetError as exc:
        raise _refused(exc) from exc
    await audit(request, "sheet.created", row.name, {"space": space.label})
    return _full(row)


@router.get("/{sheet_id}")
async def get_sheet(sheet_id: UUID, request: Request, tz: str | None = None) -> dict[str, Any]:
    return _full(await _sheet_or_404(request, sheet_id), tz)


@router.get("/{sheet_id}/version")
async def sheet_version(sheet_id: UUID, request: Request) -> dict[str, Any]:
    """What an open grid polls: whether anyone has changed the sheet since it loaded."""
    row = await _sheet_or_404(request, sheet_id)
    return {"version": row.version, "updated_by": row.updated_by}


@router.post("/{sheet_id}/edits")
async def edit_sheet(
    sheet_id: UUID, body: Edits, request: Request, tz: str | None = None
) -> dict[str, Any]:
    await _sheet_or_404(request, sheet_id)
    try:
        row = await _service(request).edit(sheet_id, body.ops, by=await _by(request))
    except (SheetError, FormulaError, ValueError, TypeError) as exc:
        raise _refused(exc) from exc
    return _full(row, tz)


@router.patch("/{sheet_id}")
async def rename_sheet(sheet_id: UUID, body: SheetPatch, request: Request) -> dict[str, Any]:
    row = await _sheet_or_404(request, sheet_id)
    try:
        done = await _service(request).rename(row, body.name, by=await _by(request))
    except SheetError as exc:
        raise _refused(exc) from exc
    return _brief(done)


@router.delete("/{sheet_id}")
async def delete_sheet(sheet_id: UUID, request: Request) -> dict[str, Any]:
    row = await _sheet_or_404(request, sheet_id)
    await _service(request).delete(sheet_id)
    await audit(request, "sheet.deleted", row.name)
    return {"deleted": str(sheet_id)}


# --- files ----------------------------------------------------------------------------------


@router.post("/import", status_code=status.HTTP_201_CREATED)
async def import_sheet(body: ImportBody, request: Request) -> dict[str, Any]:
    """An `.xlsx` (every sheet a tab, formulas kept) or `.csv` file as a sheet."""
    try:
        data = base64.b64decode(body.data, validate=True)
    except (binascii.Error, ValueError) as exc:
        raise HTTPException(status_code=422, detail="data is not base64") from exc
    stem, _, ext = body.name.rpartition(".")
    ext = ext.lower()
    try:
        if ext in ("xlsx", "xlsm"):
            tabs = _from_xlsx(data)
        elif ext in ("csv", "tsv", "txt"):
            tabs = from_csv(_decode(data), (stem or "Sheet1")[:31])
        else:
            raise SheetError("a sheet is imported from an .xlsx or a .csv file")
    except SheetError as exc:
        raise _refused(exc) from exc
    service = _service(request)
    by = await _by(request)
    try:
        if body.sheet_id is not None:
            await _sheet_or_404(request, body.sheet_id)
            row = await service.replace(body.sheet_id, tabs, by=by)
        else:
            org = await _organization(request)
            space = await _space(request, body.project_id)
            row = await service.create(
                org, space, name=_free_name(stem or body.name), by=by, tabs=tabs
            )
    except SheetError as exc:
        raise _refused(exc) from exc
    await audit(request, "sheet.imported", row.name, {"file": body.name})
    return _full(row)


def _free_name(stem: str) -> str:
    return " ".join(re.sub(r"[_]+", " ", stem).split())[:80] or "Imported sheet"


def _decode(data: bytes) -> str:
    for encoding in ("utf-8-sig", "utf-16", "cp1252"):
        try:
            return data.decode(encoding)
        except UnicodeDecodeError:
            continue
    raise SheetError("that file is not text a CSV can be read from")


def _readable(formula: str) -> bool:
    try:
        parse(formula[1:MAX_CELL_CHARS])
    except FormulaError:
        return False
    return True


def _from_xlsx(data: bytes) -> list[Tab]:
    """Every worksheet of a workbook as a tab: what each cell holds — a formula as its
    formula, a date as a date — and the column widths and frozen panes."""
    import openpyxl
    from openpyxl.utils.exceptions import InvalidFileException

    try:
        book = openpyxl.load_workbook(io.BytesIO(data), data_only=False)
    except (
        InvalidFileException,
        zipfile.BadZipFile,
        KeyError,
        OSError,
        ValueError,
        TypeError,
    ) as exc:
        raise SheetError("that file is not an Excel workbook that can be read") from exc
    tabs: list[Tab] = []
    filled = 0
    for ws in book.worksheets[:20]:
        tab = Tab(
            name=re.sub(r"[\[\]*?/\\:!']", " ", ws.title).strip()[:31] or f"Sheet{len(tabs) + 1}"
        )
        if ws.max_row > MAX_ROWS or ws.max_column > MAX_COLS:
            raise SheetError(
                f'"{ws.title}" is {ws.max_row} x {ws.max_column}; a sheet here is at most '
                f"{MAX_ROWS:,} rows by {MAX_COLS} columns"
            )
        for row in ws.iter_rows():
            for cell in row:
                v = cell.value
                if v is None or v == "":
                    continue
                if cell.row is None or cell.column is None:  # never, for a filled cell
                    continue
                filled += 1
                if filled > MAX_CELLS:
                    raise SheetError(f"a sheet holds at most {MAX_CELLS:,} filled cells")
                key = cell_name(cell.row - 1, cell.column - 1)
                fmt: dict[str, Any] = {}
                if isinstance(v, dt.datetime | dt.date):
                    day = v if isinstance(v, dt.datetime) else dt.datetime.combine(v, dt.time())
                    text = day.strftime(
                        "%Y-%m-%d %H:%M:%S" if day.time() != dt.time() else "%Y-%m-%d"
                    )
                    fmt["num"] = "datetime" if day.time() != dt.time() else "date"
                elif isinstance(v, dt.time):
                    text = v.strftime("%H:%M:%S")
                elif isinstance(v, bool):
                    text = "TRUE" if v else "FALSE"
                elif isinstance(v, int | float):
                    text = repr(float(v)) if isinstance(v, float) else str(v)
                    code = cell.number_format or ""
                    if "%" in code:
                        fmt["num"] = "percent"
                    elif any(sign in code for sign in ("$", "₹", "€", "£")):
                        fmt["num"] = "currency"
                        fmt["cur"] = next(s for s in ("$", "₹", "€", "£") if s in code)
                else:
                    text = str(v)
                    if not text.startswith("=") and text_number(text) is not None:
                        text = "'" + text  # Excel kept it as text; so does the sheet here
                    elif text.startswith("=") and len(text) > 1 and not _readable(text):
                        # A formula this sheet can't work out (a table's `[Column]`, a
                        # link to another workbook) comes in as its text, not as a
                        # refusal of the whole file.
                        text = "'" + text
                if cell.font is not None and cell.font.b:
                    fmt["b"] = True
                if cell.font is not None and cell.font.i:
                    fmt["i"] = True
                tab.cells[key] = text[:MAX_CELL_CHARS]
                if fmt:
                    tab.formats[key] = fmt
        for letter, dim in ws.column_dimensions.items():
            if dim.width:
                tab.widths[letter] = max(24, min(int(dim.width * 7 + 5), 800))
        if ws.freeze_panes:
            r, c = parse_cell(str(ws.freeze_panes))
            tab.freeze = (min(r, 20), min(c, 10))
        tabs.append(tab)
    if not tabs:
        raise SheetError("that workbook has no sheets")
    return tabs


@router.get("/{sheet_id}/export")
async def export_sheet(
    sheet_id: UUID,
    request: Request,
    kind: Literal["xlsx", "csv"] = Query("xlsx", alias="format"),
    tab: str | None = None,
    tz: str | None = None,
) -> Response:
    row = await _sheet_or_404(request, sheet_id)
    opened = SheetService.open(row, now=_now(tz))
    safe = re.sub(r"[^\w .-]+", "", row.name).strip() or "sheet"
    if kind == "csv":
        try:
            body = to_csv(opened.tabs, opened.computed, tab).encode("utf-8-sig")
        except SheetError as exc:
            raise _refused(exc) from exc
        media = "text/csv; charset=utf-8"
        filename = f"{safe}.csv"
    else:
        body = _to_xlsx(opened)
        media = "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
        filename = f"{safe}.xlsx"
    return Response(
        content=body,
        media_type=media,
        headers={"Content-Disposition": f'attachment; filename="{filename}"'},
    )


def _to_xlsx(opened: Any) -> bytes:
    """The workbook Excel opens: formulas as formulas (Excel works them out again),
    typed values as values, dates as dates, with bold, italics, fills and widths."""
    import openpyxl
    from openpyxl.styles import Alignment, Font, PatternFill

    from runtime.domain.formulas import to_date
    from runtime.domain.sheets import literal

    book = openpyxl.Workbook()
    for blank in list(book.worksheets):  # the one a new workbook starts with
        book.remove(blank)
    for tab in opened.tabs:
        ws = book.create_sheet(tab.name)
        for key, raw in tab.cells.items():
            r, c = parse_cell(key)
            fmt = tab.formats.get(key, {})
            cell = ws.cell(row=r + 1, column=c + 1)
            if raw.startswith("="):
                cell.value = raw
            else:
                v = literal(raw)
                if isinstance(v, float) and fmt.get("num") in ("date", "datetime"):
                    day = to_date(v)
                    secs = round((v - int(v)) * 86400)
                    cell.value = dt.datetime.combine(day, dt.time()) + dt.timedelta(seconds=secs)
                    cell.number_format = (
                        "yyyy-mm-dd" if fmt["num"] == "date" else "yyyy-mm-dd hh:mm"
                    )
                elif isinstance(v, float) and v.is_integer() and abs(v) < 1e15:
                    cell.value = int(v)
                else:
                    cell.value = v
            num = fmt.get("num")
            dp = fmt.get("dp")
            places = "." + "0" * int(dp) if dp else ""
            if num == "percent":
                cell.number_format = f"0{places}%"
            elif num == "number":
                cell.number_format = f"#,##0{places if dp is not None else '.00'}"
            elif num == "currency":
                cell.number_format = (
                    f'"{fmt.get("cur") or "₹"}"#,##0{places if dp is not None else ".00"}'
                )
            if fmt.get("b") or fmt.get("i") or fmt.get("color"):
                cell.font = Font(
                    bold=bool(fmt.get("b")),
                    italic=bool(fmt.get("i")),
                    color=str(fmt["color"]).lstrip("#") if fmt.get("color") else None,
                )
            if fmt.get("fill"):
                color = str(fmt["fill"]).lstrip("#")
                cell.fill = PatternFill(start_color=color, end_color=color, fill_type="solid")
            if fmt.get("align"):
                cell.alignment = Alignment(horizontal=fmt["align"])
        for letter, px in tab.widths.items():
            ws.column_dimensions[letter].width = max(1, (px - 5) / 7)
        if tab.freeze != (0, 0):
            ws.freeze_panes = f"{col_name(tab.freeze[1])}{tab.freeze[0] + 1}"
    out = io.BytesIO()
    book.save(out)
    return out.getvalue()


# --- the calculator --------------------------------------------------------------------------


@calc_router.post("")
async def calc(body: CalcBody) -> dict[str, Any]:
    """`12*(3+4)`, `PMT(8%/12,60,-500000)`, `CONVERT(5,"mi","km")`, `sqrt(2)`."""
    try:
        value, shown = calculate(body.expression, now=_now(body.tz))
    except FormulaError as exc:
        raise HTTPException(status_code=422, detail=str(exc)) from exc
    return {"expression": body.expression, "value": as_json(value), "text": shown}


@calc_router.get("/units")
async def units() -> dict[str, Any]:
    """The unit names CONVERT knows, for the calculator's converter."""
    return {"units": UNITS_BY_KIND}
