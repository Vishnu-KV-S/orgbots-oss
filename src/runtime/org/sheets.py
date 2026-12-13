"""Sheets, as the graph and the API see them: listing a space's sheets, editing one, and
reading one out for an agent.

A person edits a sheet from the grid (`/v1/sheets`); an agent with `write_sheet` and reads
it with `read_sheet`. Both go through `SheetService`, so both get the same limits and the
same arithmetic (`domain.sheets`, `domain.formulas`), and an edit is applied under the
sheet's row lock to the sheet as it is then — a person's cell and an agent's at the same
moment are both kept.

**An agent can make and fill sheets, never delete them.** Deleting is a person's, from
the app. What an agent writes is idempotent per step — a cell set twice is the same cell
— so a step retried after a crash does not add a second copy of anything.
"""

from __future__ import annotations

import datetime as dt
import uuid
from collections.abc import Sequence
from dataclasses import dataclass
from typing import Any

from runtime.domain.formulas import cell_name, parse_cell
from runtime.domain.ids import OrganizationId
from runtime.domain.sheets import (
    MAX_NAME_CHARS,
    MAX_SHEETS,
    Computed,
    SheetError,
    Tab,
    add_tab,
    apply,
    check_tabs,
    compute,
    format_cells,
    new_tabs,
    render,
    set_cells,
    set_rows,
    tabs_from_json,
    tabs_to_json,
)
from runtime.org.spaces import Space, SpaceRefusedError, for_bot
from runtime.persistence.repositories.bots import BotRow
from runtime.persistence.repositories.sheets import SheetRow
from runtime.persistence.uow import UnitOfWork, UnitOfWorkFactory

IN_PROMPT = 12
"""Sheets an agent's prompt names; it lists the rest with `list_sheets`."""


@dataclass(frozen=True, slots=True)
class Opened:
    """A sheet with its values worked out."""

    row: SheetRow
    tabs: list[Tab]
    computed: Computed


def sheet_name(name: str) -> str:
    name = " ".join((name or "").split())
    if not name:
        raise SheetError("a sheet needs a name")
    if len(name) > MAX_NAME_CHARS:
        raise SheetError(f"a sheet's name is at most {MAX_NAME_CHARS} characters")
    return name


class SheetService:
    def __init__(self, uow_factory: UnitOfWorkFactory) -> None:
        self._uow = uow_factory

    # --- for people ------------------------------------------------------------------

    async def in_space(self, organization_id: OrganizationId, space: Space) -> list[SheetRow]:
        async with self._uow() as uow:
            return await uow.sheets.in_space(
                organization_id, space.project_id, space.owner_member_id
            )

    async def create(
        self,
        organization_id: OrganizationId,
        space: Space,
        *,
        name: str,
        by: str,
        tabs: Sequence[Tab] | None = None,
        sheet_id: uuid.UUID | None = None,
    ) -> SheetRow:
        """A new sheet in a space. A name already taken there is refused: people and
        agents find sheets by name. With `sheet_id` an existing sheet of that id is
        returned as it is — a retried step."""
        name = sheet_name(name)
        if tabs is not None:
            check_tabs(tabs)
        async with self._uow.transaction() as uow:
            if sheet_id is not None and (same := await uow.sheets.get(sheet_id)) is not None:
                return same
            await self._check_new(uow, organization_id, space, name)
            sid = sheet_id or uuid.uuid4()
            await uow.sheets.create(
                sid,
                organization_id,
                project_id=space.project_id,
                owner_member_id=space.owner_member_id,
                name=name,
                tabs=tabs_to_json(tabs or new_tabs()),
                created_by=by,
            )
            if space.project_id is not None:
                await uow.projects.touch(space.project_id)
            row = await uow.sheets.get(sid)
        assert row is not None
        return row

    @staticmethod
    async def _check_new(
        uow: UnitOfWork, organization_id: OrganizationId, space: Space, name: str
    ) -> None:
        existing = await uow.sheets.in_space(
            organization_id, space.project_id, space.owner_member_id
        )
        if len(existing) >= MAX_SHEETS:
            raise SheetError(f"a space holds at most {MAX_SHEETS} sheets")
        if any(s.name.lower() == name.lower() for s in existing):
            raise SheetError(f'there is a sheet called "{name}" here already')

    async def get(self, sheet_id: uuid.UUID) -> SheetRow | None:
        async with self._uow() as uow:
            return await uow.sheets.get(sheet_id)

    @staticmethod
    def open(row: SheetRow, *, now: dt.datetime | None = None) -> Opened:
        tabs = tabs_from_json(row.tabs)
        return Opened(row, tabs, compute(tabs, now=now))

    async def edit(
        self, sheet_id: uuid.UUID, ops: Sequence[dict[str, Any]], *, by: str
    ) -> SheetRow:
        """Apply edits in order, all or none."""
        async with self._uow.transaction() as uow:
            row = await uow.sheets.get(sheet_id, for_update=True)
            if row is None:
                raise SheetError("that sheet is gone")
            tabs = tabs_from_json(row.tabs)
            for op in ops:
                apply(tabs, op)
            await uow.sheets.save(sheet_id, tabs=tabs_to_json(tabs), updated_by=by)
            if row.project_id is not None:
                await uow.projects.touch(row.project_id)
            done = await uow.sheets.get(sheet_id)
        assert done is not None
        return done

    async def replace(self, sheet_id: uuid.UUID, tabs: Sequence[Tab], *, by: str) -> SheetRow:
        """Every tab at once — an imported file over an existing sheet."""
        check_tabs(tabs)
        async with self._uow.transaction() as uow:
            await uow.sheets.save(sheet_id, tabs=tabs_to_json(tabs), updated_by=by)
            row = await uow.sheets.get(sheet_id)
        assert row is not None
        return row

    async def rename(self, row: SheetRow, name: str, *, by: str) -> SheetRow:
        name = sheet_name(name)
        async with self._uow.transaction() as uow:
            if name.lower() != row.name.lower():
                await self._check_new(
                    uow,
                    row.organization_id,
                    Space(row.project_id, row.owner_member_id, ""),
                    name,
                )
            await uow.sheets.rename(row.id, name, by)
            done = await uow.sheets.get(row.id)
        assert done is not None
        return done

    async def delete(self, sheet_id: uuid.UUID) -> None:
        async with self._uow.transaction() as uow:
            await uow.sheets.delete(sheet_id)

    # --- for agents --------------------------------------------------------------------

    async def for_prompt(self, bot: BotRow) -> str:
        """The sheets in a bot's own space, for its system prompt — a main agent's main
        space, a project agent's project. Nothing for a bot with neither."""
        async with self._uow() as uow:
            try:
                space = await for_bot(uow, bot, None)
            except SpaceRefusedError:
                return ""
            rows = await uow.sheets.in_space(
                bot.organization_id, space.project_id, space.owner_member_id
            )
        where = "your person's main space" if space.is_main else f'project "{space.label}"'
        if not rows:
            return f"Sheets ({where}): none yet."
        shown = [f'"{r.name}" — tabs: {_tab_names(r)}' for r in rows[:IN_PROMPT]]
        more = f" (and {len(rows) - IN_PROMPT} more: list_sheets)" if len(rows) > IN_PROMPT else ""
        return f"Sheets ({where}):\n" + "\n".join(f"- {s}" for s in shown) + more

    async def _space_and_sheet(
        self, uow: UnitOfWork, bot: BotRow, project: str | None, name: str, *, lock: bool = False
    ) -> tuple[Space, SheetRow | None]:
        space = await for_bot(uow, bot, project)
        row = await uow.sheets.named(
            bot.organization_id,
            space.project_id,
            space.owner_member_id,
            name,
            for_update=lock,
        )
        return space, row

    async def list_for(self, bot: BotRow, project: str | None) -> str:
        async with self._uow() as uow:
            space = await for_bot(uow, bot, project)
            rows = await uow.sheets.in_space(
                bot.organization_id, space.project_id, space.owner_member_id
            )
        where = "your person's main space" if space.is_main else f'project "{space.label}"'
        if not rows:
            return f"No sheets in {where} yet; write_sheet with a new name makes one."
        return f"Sheets in {where}:\n" + "\n".join(
            f'- "{r.name}" — tabs: {_tab_names(r)}; last changed by {r.updated_by or r.created_by}'
            for r in rows
        )

    async def read_for(
        self,
        bot: BotRow,
        *,
        project: str | None,
        name: str,
        tab: str | None,
        area: str | None,
    ) -> tuple[SheetRow, str]:
        async with self._uow() as uow:
            space, row = await self._space_and_sheet(uow, bot, project, name)
        if row is None:
            raise SheetError(await self._missing(bot, space, name))
        opened = self.open(row)
        return row, render(opened.tabs, opened.computed, tab, area)

    async def write_for(
        self,
        bot: BotRow,
        *,
        run_id: Any,
        step: int,
        project: str | None,
        name: str,
        tab: str | None = None,
        cells: dict[str, Any] | None = None,
        rows: Sequence[Sequence[Any]] | None = None,
        at: str | None = None,
        area: str | None = None,
        fmt: dict[str, Any] | None = None,
    ) -> tuple[SheetRow, bool, str]:
        """Write cells, a block of rows, and/or a format into a sheet, making the sheet
        (and the tab) if there is none by that name. Returns `(sheet, created, what the
        written range now shows)`."""
        by = bot.name
        created = False
        async with self._uow.transaction() as uow:
            space, row = await self._space_and_sheet(uow, bot, project, name, lock=True)
            if row is None:
                clean = sheet_name(name)
                await self._check_new(uow, bot.organization_id, space, clean)
                sid = uuid.uuid5(uuid.NAMESPACE_URL, f"botsheet:{run_id}:{step}")
                await uow.sheets.create(
                    sid,
                    bot.organization_id,
                    project_id=space.project_id,
                    owner_member_id=space.owner_member_id,
                    name=clean,
                    tabs=tabs_to_json(new_tabs([(tab or "").strip() or "Sheet1"])),
                    created_by=by,
                )
                row = await uow.sheets.get(sid, for_update=True)
                assert row is not None
                created = True
            tabs = tabs_from_json(row.tabs)
            if (tab or "").strip() and not any(
                t.name.lower() == (tab or "").strip().lower() for t in tabs
            ):
                add_tab(tabs, tab or "")
            written: list[str] = []
            if rows:
                written += set_rows(tabs, tab, (at or "A1").strip(), rows)
            if cells:
                written += set_cells(tabs, tab, cells)
            if fmt:
                if not (area or "").strip():
                    raise SheetError("a format needs `range` — the cells it is for, like B2:B9")
                format_cells(tabs, tab, area or "", fmt)
            if not (written or fmt or created):
                raise SheetError("write_sheet needs `cells`, `rows` or a `format` to write")
            await uow.sheets.save(row.id, tabs=tabs_to_json(tabs), updated_by=by)
            if space.project_id is not None:
                await uow.projects.touch(space.project_id)
            saved = await uow.sheets.get(row.id)
        assert saved is not None
        opened = self.open(saved)
        shown = render(opened.tabs, opened.computed, tab, _span(written) if written else None)
        return saved, created, shown

    async def _missing(self, bot: BotRow, space: Space, name: str) -> str:
        async with self._uow() as uow:
            rows = await uow.sheets.in_space(
                bot.organization_id, space.project_id, space.owner_member_id
            )
        known = ", ".join(f'"{r.name}"' for r in rows[:20]) or "none yet"
        where = "your person's main space" if space.is_main else f'project "{space.label}"'
        return f'no sheet called "{name}" in {where} (its sheets: {known})'


def _tab_names(row: SheetRow) -> str:
    return ", ".join(str(t.get("name") or "") for t in row.tabs)


def _span(cells: Sequence[str]) -> str:
    """The smallest range holding every written cell, for showing what was written."""
    points = [parse_cell(c) for c in cells]
    top = min(r for r, _ in points)
    left = min(c for _, c in points)
    bottom = max(r for r, _ in points)
    right = max(c for _, c in points)
    return f"{cell_name(top, left)}:{cell_name(bottom, right)}"
