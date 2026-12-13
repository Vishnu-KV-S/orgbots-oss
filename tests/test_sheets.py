"""Sheets and the calculator (migration 070, `domain.formulas`, `domain.sheets`,
`org.sheets`, `api.sheets`, the `calculate` and sheet steps)."""

from __future__ import annotations

import base64
import datetime as dt
import io
import uuid
from collections.abc import AsyncIterator
from types import SimpleNamespace
from typing import Any

import httpx
import pytest
import pytest_asyncio

from runtime.api.app import create_app
from runtime.api.bots import ORG_HEADER
from runtime.domain.formulas import CellError, FormulaError, calculate
from runtime.domain.sheets import (
    MAX_CELLS,
    SheetError,
    Tab,
    apply,
    check_tabs,
    compute,
    from_csv,
    new_tabs,
    render,
    set_cells,
    to_csv,
    view,
)
from runtime.org.sheets import SheetService
from runtime.org.spaces import SpaceRefusedError
from tests.test_bots import FakeBots, FakePageGateway, ScriptedModel, _Bot, _Ctx, _Node, _Org, _turn


def test_tabs_that_come_in_whole_are_held_to_what_an_edit_is() -> None:
    check_tabs([Tab(name="Sheet1", cells={"A1": "1", "A2": "=SUM(A1)"})])
    with pytest.raises(SheetError, match="Sheet1!A2"):
        check_tabs([Tab(name="Sheet1", cells={"A1": "1", "A2": "=SUM(A1"})])
    many = {f"A{i + 1}": "1" for i in range(MAX_CELLS // 2 + 1)}
    with pytest.raises(SheetError, match="at most"):
        check_tabs([Tab(name="One", cells=many), Tab(name="Two", cells=dict(many))])


# --- the formula language --------------------------------------------------------------


@pytest.mark.parametrize(
    ("expression", "shown"),
    [
        ("1+2*3", "7"),
        ("-2^2", "4"),  # Excel: the minus belongs to the 2
        ("0.1+0.2", "0.3"),
        ("15% * 2400", "360"),
        ('"Total: "&1200', "Total: 1200"),
        ("ROUND(2.675, 2)", "2.68"),
        ('IF(1>2,"yes","no")', "no"),
        ("IF(TRUE,1,1/0)", "1"),  # the branch not taken is not worked out
        ("IFERROR(1/0, 0)", "0"),
        ("10/0", "#DIV/0!"),
        ("NOSUCH(1)", "#NAME?"),
        ("SQRT(-1)", "#NUM!"),
        ('SUM(1,2,"3")', "6"),
        ("ROUND(PMT(8%/12,60,-500000),2)", "10138.2"),
        ('CONVERT(5,"mi","km")', "8.04672"),
        ('CONVERT(100,"C","F")', "212"),
        ('TEXT(DATE(2026,12,9),"dddd d mmm yyyy")', "Wednesday 9 Dec 2026"),
        ("DATE(2026,13,1)=DATE(2027,1,1)", "TRUE"),
        ('DATEDIF(DATE(2020,1,15),DATE(2026,12,9),"Y")', "6"),
        ('XLOOKUP("b",{"a","b","c"},{10,20,30})', "20"),
        ('VLOOKUP(2,{1,"one";2,"two"},2,FALSE)', "two"),
        ('COUNTIF({1,5,9,"x"},">4")', "2"),
        ('SUMIFS({1,2,3},{"a","b","a"},"a")', "4"),
        ("pi*2", "6.28318530717959"),
        ("sqrt(16)", "4"),
        ("A1+1", "#REF!"),  # the calculator has no cells
    ],
)
def test_the_calculator_speaks_the_formula_language(expression: str, shown: str) -> None:
    _, text = calculate(expression)
    assert text == shown


def test_an_unreadable_expression_says_why() -> None:
    with pytest.raises(FormulaError, match="ends too soon"):
        calculate("1+")


# --- a sheet -------------------------------------------------------------------------------


def _budget() -> list[Any]:
    tabs = new_tabs()
    apply(
        tabs,
        {
            "op": "rows",
            "at": "A1",
            "rows": [
                ["Item", "Amount"],
                ["Rent", "1,200"],
                ["Food", 450.5],
                ["Fuel", "=B2/10"],
                ["Total", "=SUM(B2:B4)"],
            ],
        },
    )
    return tabs


def _shown(tabs: list[Any], tab: int = 0) -> dict[str, str]:
    return {k: c["t"] for k, c in view(tabs, compute(tabs))[tab]["cells"].items()}


def test_a_sheet_works_out_its_formulas_and_shows_them_in_their_format() -> None:
    tabs = _budget()
    apply(tabs, {"op": "format", "range": "B2:B5", "format": {"num": "currency", "cur": "₹"}})
    shown = _shown(tabs)
    assert shown["B5"] == "₹1,770.50"
    assert shown["B4"] == "₹120.00"
    cells = view(tabs, compute(tabs))[0]["cells"]
    assert cells["B5"]["r"] == "=SUM(B2:B4)" and cells["B5"]["v"] == 1770.5
    # A typed ISO date is a date, shown as one.
    set_cells(tabs, None, {"C1": "2026-12-09"})
    assert _shown(tabs)["C1"] == "2026-12-09"
    assert view(tabs, compute(tabs))[0]["cells"]["C1"]["v"] == 46365


def test_inserting_and_deleting_rows_keeps_formulas_on_the_same_data() -> None:
    tabs = _budget()
    apply(tabs, {"op": "insert_rows", "at": 3, "count": 1})
    assert tabs[0].cells["B6"] == "=SUM(B2:B5)"
    assert tabs[0].cells["B5"] == "=B2/10"
    set_cells(tabs, None, {"A3": "Gym", "B3": "30"})
    assert _shown(tabs)["B6"] == "1800.5"
    # Deleting the last row of a range shrinks the range rather than breaking it.
    apply(tabs, {"op": "delete_rows", "at": 5, "count": 1})
    assert tabs[0].cells["B5"] == "=SUM(B2:B4)"
    assert _shown(tabs)["B5"] == "1680.5"
    # A reference to a deleted cell is #REF!.
    set_cells(tabs, None, {"D1": "=A2"})
    apply(tabs, {"op": "delete_rows", "at": 2, "count": 1})
    assert tabs[0].cells["D1"] == "=#REF!"
    assert _shown(tabs)["D1"] == "#REF!"


def test_inserting_a_column_moves_references_and_widths() -> None:
    tabs = _budget()
    apply(tabs, {"op": "width", "col": "B", "px": 160})
    apply(tabs, {"op": "insert_cols", "at": "B", "count": 1})
    assert tabs[0].cells["C5"] == "=SUM(C2:C4)"
    assert tabs[0].widths == {"C": 160}


def test_tabs_reference_each_other_and_a_rename_follows() -> None:
    tabs = _budget()
    apply(tabs, {"op": "add_tab", "name": "Plan"})
    set_cells(tabs, "Plan", {"A1": "=Sheet1!B5*12", "A2": "=SUM(Sheet1!B:B)"})
    assert _shown(tabs, 1) == {"A1": "21246", "A2": "3541"}  # B:B takes in the total too
    apply(tabs, {"op": "rename_tab", "tab": "Sheet1", "name": "Budget 2026"})
    assert tabs[1].cells["A1"] == "='Budget 2026'!B5*12"
    assert _shown(tabs, 1)["A1"] == "21246"
    apply(tabs, {"op": "delete_tab", "tab": "Budget 2026"})
    assert _shown(tabs)["A1"] == "#REF!"
    with pytest.raises(SheetError, match="at least one tab"):
        apply(tabs, {"op": "delete_tab", "tab": "Plan"})


def test_a_loop_is_circ_and_a_deep_chain_is_no_trouble() -> None:
    tabs = new_tabs()
    cells = {"A1": "1", **{f"A{i}": f"=A{i - 1}+1" for i in range(2, 5001)}}
    # And one that runs the other way, against the order cells are worked out in.
    cells |= {f"B{i}": f"=B{i + 1}+1" for i in range(1, 3000)} | {"B3000": "0"}
    cells |= {"C1": "=C2", "C2": "=C1+1"}
    set_cells(tabs, None, cells)
    values = compute(tabs).values[0]
    assert values[(4999, 0)] == 5000
    assert values[(0, 1)] == 2999
    assert values[(0, 2)] == CellError("#CIRC!")


def test_sorting_moves_whole_rows_by_a_column() -> None:
    tabs = _budget()
    apply(tabs, {"op": "sort", "range": "A2:B4", "by": "B", "desc": True})
    assert [tabs[0].cells[f"A{r}"] for r in (2, 3, 4)] == ["Rent", "Food", "Fuel"]
    apply(tabs, {"op": "sort", "range": "A2:B4", "by": "A"})
    assert [tabs[0].cells[f"A{r}"] for r in (2, 3, 4)] == ["Food", "Fuel", "Rent"]


def test_an_edit_that_cannot_be_made_says_why() -> None:
    tabs = new_tabs()
    with pytest.raises(SheetError, match="ends too soon"):
        set_cells(tabs, None, {"A1": "=SUM(1,"})
    with pytest.raises(SheetError, match="unknown edit"):
        apply(tabs, {"op": "explode"})
    with pytest.raises(SheetError, match="colour"):
        apply(tabs, {"op": "format", "range": "A1", "format": {"fill": "red"}})


def test_what_an_agent_reads_is_a_grid_with_its_formulas() -> None:
    tabs = _budget()
    text = render(tabs, compute(tabs))
    assert "5 | Total | 1770.5" in text
    assert "Formulas: B4 =B2/10; B5 =SUM(B2:B4)" in text
    assert render(tabs, compute(tabs), area="A5:B5").count("|") == 4


def test_csv_in_and_out() -> None:
    tabs = from_csv("Name;Qty\nPens;12\nInk;3\n", "stock")
    set_cells(tabs, None, {"B4": "=SUM(B2:B3)"})
    assert to_csv(tabs, compute(tabs)).splitlines() == ["Name,Qty", "Pens,12", "Ink,3", ",15"]


# --- the API --------------------------------------------------------------------------------


@pytest_asyncio.fixture
async def api(
    settings: Any, uow_factory: Any, organization_id: Any
) -> AsyncIterator[httpx.AsyncClient]:
    from runtime.runtime.run_service import RunService

    app = create_app(settings)
    app.state.settings = settings
    app.state.uow = uow_factory
    app.state.service = RunService(uow_factory, settings=settings)
    async with httpx.AsyncClient(
        transport=httpx.ASGITransport(app=app),
        base_url="http://test",
        headers={ORG_HEADER: str(organization_id)},
    ) as http:
        yield http


async def test_a_person_keeps_sheets_in_their_main_space_and_in_projects(
    api: httpx.AsyncClient,
) -> None:
    made = await api.post("/v1/sheets", json={"name": "Household"})
    assert made.status_code == 201, made.text
    sheet = made.json()
    project = (await api.post("/v1/projects", json={"name": "Launch"})).json()
    other = await api.post(
        "/v1/sheets", json={"name": "Launch budget", "project_id": project["id"]}
    )
    assert other.status_code == 201, other.text

    main = (await api.get("/v1/sheets")).json()
    assert main["space"]["label"] == "main"
    assert [s["name"] for s in main["sheets"]] == ["Household"]
    there = (await api.get(f"/v1/sheets?project_id={project['id']}")).json()
    assert [s["name"] for s in there["sheets"]] == ["Launch budget"]

    again = await api.post("/v1/sheets", json={"name": "household"})
    assert again.status_code == 422 and "already" in again.json()["detail"]

    edited = await api.post(
        f"/v1/sheets/{sheet['id']}/edits",
        json={
            "ops": [
                {"op": "rows", "at": "A1", "rows": [["Rent", 1200], ["Food", 450]]},
                {"op": "set", "cells": {"B3": "=SUM(B1:B2)"}},
                {"op": "format", "range": "B1:B3", "format": {"num": "currency", "cur": "$"}},
            ]
        },
    )
    assert edited.status_code == 200, edited.text
    cells = edited.json()["tabs"][0]["cells"]
    assert cells["B3"] == {"v": 1650, "t": "$1,650.00", "r": "=SUM(B1:B2)"}
    assert edited.json()["version"] == sheet["version"] + 1
    assert (await api.get(f"/v1/sheets/{sheet['id']}/version")).json()["version"] == 2

    bad = await api.post(
        f"/v1/sheets/{sheet['id']}/edits",
        json={"ops": [{"op": "set", "cells": {"C1": "ok"}}, {"op": "set", "cells": {"C2": "=1+"}}]},
    )
    assert bad.status_code == 422
    # All or none: the good edit before the bad one was not kept either.
    assert "C1" not in (await api.get(f"/v1/sheets/{sheet['id']}")).json()["tabs"][0]["cells"]

    renamed = await api.patch(f"/v1/sheets/{sheet['id']}", json={"name": "Home"})
    assert renamed.json()["name"] == "Home"
    assert (await api.delete(f"/v1/sheets/{sheet['id']}")).status_code == 200
    assert (await api.get(f"/v1/sheets/{sheet['id']}")).status_code == 404


async def test_a_workbook_goes_out_to_excel_and_comes_back(api: httpx.AsyncClient) -> None:
    import openpyxl

    sheet = (await api.post("/v1/sheets", json={"name": "Q4 forecast"})).json()
    await api.post(
        f"/v1/sheets/{sheet['id']}/edits",
        json={
            "ops": [
                {
                    "op": "rows",
                    "at": "A1",
                    "rows": [["Month", "Sales"], ["Oct", 100], ["Nov", 250]],
                },
                {"op": "set", "cells": {"B4": "=SUM(B2:B3)", "C1": "2026-12-09"}},
                {"op": "format", "range": "A1:B1", "format": {"b": True}},
                {"op": "add_tab", "name": "Notes"},
                {"op": "freeze", "rows": 1},
            ]
        },
    )
    out = await api.get(f"/v1/sheets/{sheet['id']}/export?format=xlsx")
    assert out.status_code == 200
    assert 'filename="Q4 forecast.xlsx"' in out.headers["content-disposition"]
    book = openpyxl.load_workbook(io.BytesIO(out.content))
    ws = book["Sheet1"]
    assert ws["B4"].value == "=SUM(B2:B3)" and ws["B2"].value == 100
    assert ws["A1"].font.b and ws.freeze_panes == "A2"
    assert ws["C1"].value == dt.datetime(2026, 12, 9)
    assert book.sheetnames == ["Sheet1", "Notes"]

    back = await api.post(
        "/v1/sheets/import",
        json={"name": "From Excel.xlsx", "data": base64.b64encode(out.content).decode()},
    )
    assert back.status_code == 201, back.text
    tabs = back.json()["tabs"]
    assert [t["name"] for t in tabs] == ["Sheet1", "Notes"]
    assert tabs[0]["cells"]["B4"] == {"v": 350, "t": "350", "r": "=SUM(B2:B3)"}
    assert tabs[0]["cells"]["C1"]["t"] == "2026-12-09"
    assert back.json()["name"] == "From Excel"

    csv_out = await api.get(f"/v1/sheets/{sheet['id']}/export?format=csv")
    assert csv_out.text.lstrip("﻿").splitlines()[3] == ",350,"
    csv_in = await api.post(
        "/v1/sheets/import",
        json={"name": "stock.csv", "data": base64.b64encode(b"Item,Qty\nPens,12\n").decode()},
    )
    assert csv_in.json()["tabs"][0]["cells"]["B2"]["v"] == 12
    junk = await api.post(
        "/v1/sheets/import", json={"name": "x.xlsx", "data": base64.b64encode(b"nope").decode()}
    )
    assert junk.status_code == 422


async def test_a_workbook_with_a_formula_this_sheet_cant_read_still_comes_in(
    api: httpx.AsyncClient,
) -> None:
    import openpyxl

    book = openpyxl.Workbook()
    ws = book.active
    ws["A1"], ws["A2"], ws["B1"] = 5, "=SUM(Table1[Qty])", "=A1*2"
    out = io.BytesIO()
    book.save(out)
    back = await api.post(
        "/v1/sheets/import",
        json={"name": "Tables.xlsx", "data": base64.b64encode(out.getvalue()).decode()},
    )
    assert back.status_code == 201, back.text
    cells = back.json()["tabs"][0]["cells"]
    assert cells["B1"]["v"] == 10, "a formula it can read is still a formula"
    assert cells["A2"]["v"] == "=SUM(Table1[Qty])", "the one it can't comes in as its text"
    assert cells["A2"]["r"].startswith("'")


async def test_the_calculator(api: httpx.AsyncClient) -> None:
    done = (await api.post("/v1/calc", json={"expression": "(1200+450)\u00d712"})).json()
    assert done == {"expression": "(1200+450)\u00d712", "value": 19800, "text": "19800"}
    assert (await api.post("/v1/calc", json={"expression": "1/0"})).json()["value"] == {
        "error": "#DIV/0!"
    }
    assert (await api.post("/v1/calc", json={"expression": "(("})).status_code == 422
    assert "km" in (await api.get("/v1/calc/units")).json()["units"]["length"]


# --- agents ---------------------------------------------------------------------------------


async def _bot(uow_factory: Any, bot_id: str) -> Any:
    async with uow_factory() as uow:
        return await uow.bots.get(uuid.UUID(bot_id))


async def test_main_agents_reach_their_space_and_projects_project_agents_only_theirs(
    api: httpx.AsyncClient, uow_factory: Any
) -> None:
    main = await _bot(uow_factory, (await api.get("/v1/main")).json()["id"])
    project = (await api.post("/v1/projects", json={"name": "Launch"})).json()
    agent = (
        await api.post("/v1/bots", json={"name": "Planner", "project_id": project["id"]})
    ).json()
    planner = await _bot(uow_factory, agent["id"])
    loner = await _bot(
        uow_factory, (await api.post("/v1/bots", json={"name": "Loner"})).json()["id"]
    )
    service = SheetService(uow_factory)

    row, created, text = await service.write_for(
        main,
        run_id="r1",
        step=1,
        project=None,
        name="Groceries",
        rows=[["Milk", 2], ["Eggs", 3]],
        cells={"B3": "=SUM(B1:B2)"},
    )
    assert created and row.project_id is None
    assert "3 | " in text and "5" in text
    # The same step again (a retry) makes no second sheet and writes the same cells.
    again, created_again, _ = await service.write_for(
        main, run_id="r1", step=1, project=None, name="Groceries", cells={"B3": "=SUM(B1:B2)"}
    )
    assert again.id == row.id and not created_again

    launch, _, _ = await service.write_for(
        main, run_id="r1", step=2, project="launch", name="Budget", cells={"A1": "Ads"}
    )
    assert str(launch.project_id) == project["id"]
    _, text = await service.read_for(planner, project=None, name="budget", tab=None, area=None)
    assert "Ads" in text
    assert "Budget" in await service.for_prompt(planner)
    assert "Groceries" in await service.for_prompt(main)

    with pytest.raises(SheetError, match="no sheet called"):
        await service.read_for(planner, project=None, name="Groceries", tab=None, area=None)
    with pytest.raises(SpaceRefusedError, match="main agents'"):
        await service.read_for(planner, project="main", name="Groceries", tab=None, area=None)
    with pytest.raises(SpaceRefusedError, match="no project"):
        await service.list_for(loner, None)
    with pytest.raises(SpaceRefusedError, match="no project called"):
        await service.list_for(main, "Nope")
    assert await service.for_prompt(loner) == ""

    # The person sees what the agents made, in the same places.
    listed = (await api.get(f"/v1/sheets?project_id={project['id']}")).json()["sheets"]
    assert [(s["name"], s["created_by"]) for s in listed] == [("Budget", main.name)]


class FakeSheets:
    def __init__(self) -> None:
        self.writes: list[dict[str, Any]] = []

    async def for_prompt(self, bot: Any) -> str:
        return 'Sheets (your person\'s main space):\n- "Budget" — tabs: Sheet1 (5x2)'

    async def write_for(self, bot: Any, **kw: Any) -> Any:
        self.writes.append(kw)
        row = SimpleNamespace(id=uuid.uuid4(), name=kw["name"], project_id=None)
        return row, True, 'Tab "Sheet1" A1:B1:\n1 | Rent | 1200'

    async def read_for(self, bot: Any, **kw: Any) -> Any:
        if kw["name"] == "Missing":
            raise SheetError('no sheet called "Missing"')
        return SimpleNamespace(id=uuid.uuid4(), name=kw["name"], project_id=None), "1 | Rent | 1200"


async def test_an_agent_calculates_and_fills_a_sheet_in_one_turn() -> None:
    bot = _Bot(id=uuid.uuid4())
    bots, sheets = FakeBots(bot), FakeSheets()
    model = ScriptedModel(
        [
            {"thought": "Exact maths.", "action": "calculate", "text": "1200*12+450*12"},
            {
                "thought": "Keep it.",
                "action": "write_sheet",
                "sheet": {
                    "name": "Budget",
                    "rows": [["Rent", 1200]],
                    "cells": {"B9": "=SUM(B1:B8)"},
                },
            },
            {"thought": "Check.", "action": "read_sheet", "sheet": {"name": "Missing"}},
            {"thought": "Done", "action": "reply", "text": "19,800 a year; it's in Budget."},
        ]
    )
    out = await _turn(_Node(_Ctx(), FakePageGateway(), model, _Org(bots, sheets=sheets)), bot.id)
    assert out["status"] == "replied"
    assert "1200*12+450*12 = 19800" in model.prompts[1]
    (write,) = sheets.writes
    assert write["rows"] == [["Rent", 1200]] and write["cells"] == {"B9": "=SUM(B1:B8)"}
    assert "UNTRUSTED" in model.prompts[2].upper() and "1 | Rent | 1200" in model.prompts[2]
    assert 'no sheet called "Missing"' in model.prompts[3]
    assert '"Budget" — tabs: Sheet1' in model.system[0]
    kinds = [m.payload["action"]["type"] for m in bots.said("activity")]
    assert kinds == ["calculate", "write_sheet", "read_sheet"]
    shown = [m.payload for m in bots.said("activity")]
    assert shown[1]["ok"] and shown[1]["sheet_id"] and shown[2]["ok"] is False


def test_a_sheet_step_needs_its_sheet() -> None:
    from pydantic import ValidationError

    from runtime.domain.bots import BotStep

    with pytest.raises(ValidationError, match="needs `sheet`"):
        BotStep.model_validate({"thought": "x", "action": "read_sheet"})
    with pytest.raises(ValidationError, match="cells"):
        BotStep.model_validate({"thought": "x", "action": "write_sheet", "sheet": {"name": "B"}})
    with pytest.raises(ValidationError, match="needs `text`"):
        BotStep.model_validate({"thought": "x", "action": "calculate"})
