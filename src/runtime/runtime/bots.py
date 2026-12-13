"""Managing bots: creating them, talking to them, deciding on what they ask.

The one rule this module keeps is I1's: **a bot's run is created by
`RunService.start_run()` and nothing else.** A message to a bot is a run of its actor
with `{bot_id, turn}` as input, so it is admitted, budgeted, kill-switched and audited
exactly like a cron firing in the marketing department. A bot that has hit its budget
gets a refused run and a line in the conversation saying so, not a silent no-op.

Creating a bot publishes an actor (`bot_actor_spec`) and writes a `bots` row in the
same breath; the actor is the authority and the row is the face. Editing a bot's
brief changes the row, never the actor, so it is not a republish — what a bot *may
do* does not change when a person rewords what it *should do*. Every brief change a
person makes is a revision, like one a bot makes, so the history has no gaps.

Duplicating copies the brief and rules but not memory or conversation, the way
GrokBot documents it: a copy is a new employee with the same job description.

**A routine's turn is a message the routine sends** (`fire_routine`): the same row in
the conversation, the same bump of the turn, the same `_start` — at a lower priority,
and only once the bot is free (`busy`), because unlike a person a routine must not
supersede work in progress or expire a card the person has not answered yet.

**Sign-in details come in here and go nowhere a run can read.** A credential card's
submission is sealed into the vault (`runtime.gateway.vault`) in the same transaction
that marks the card answered, and the run it starts carries the card's id — the
values are in no run input, no message and no log line. The run's first pass fills
the form through the browser tool, which is the only thing that opens the vault.
"""

from __future__ import annotations

import secrets
import uuid
from collections.abc import Sequence
from dataclasses import dataclass
from typing import Any

from runtime.domain.bot_memory import BotBrief, brief_changes, clean_memory
from runtime.domain.bots import (
    BOT_TURN_PRIORITY,
    actor_name_for,
    host_of,
    source_of,
    steerable,
)
from runtime.domain.enums import LIVE_RUN_STATUSES, RunStatus
from runtime.domain.errors import UnknownActorError
from runtime.domain.groups import Member, route, wake_id
from runtime.domain.ids import OrganizationId, RunId
from runtime.domain.members import computer_profile
from runtime.domain.routines import ROUTINE_PRIORITY, RoutineError, routine_message
from runtime.domain.skills import SkillError
from runtime.domain.specs import StartRunRequest
from runtime.domain.templates import BotTemplate, LeaveOut, TemplateError
from runtime.domain.vault import CredentialField, check_value, same_site
from runtime.gateway.vault import Vault
from runtime.observability.logging import get_logger
from runtime.org.attention import refresh as attention_refresh
from runtime.org.bots import (
    brief_of,
    chosen_for,
    close_or_hand_over,
    publish_bot_actor,
    refresh_bot_actor,
    store_memory,
    write_brief,
)
from runtime.org.collab import settings_for, spend_of
from runtime.org.gallery import GalleryService
from runtime.org.requests import RequestService
from runtime.org.routines import RoutineService
from runtime.org.skills import adopt_skill
from runtime.org.templates import Preview, preview
from runtime.persistence.repositories.bots import BotRow
from runtime.persistence.repositories.groups import GroupRow, WakeRow
from runtime.persistence.repositories.routines import RoutineRow, RoutineRunRow
from runtime.persistence.uow import UnitOfWork, UnitOfWorkFactory
from runtime.runtime.bootstrap import Registrar
from runtime.runtime.run_service import RunService

log = get_logger("runtime.bots")


class BotNotFoundError(LookupError):
    pass


class PendingNotFoundError(LookupError):
    pass


class MemoryNotFoundError(LookupError):
    pass


class CredentialRequestNotFoundError(LookupError):
    pass


class CredentialInputError(ValueError):
    """A submission the card should not have sent. Names the field, never its value."""


@dataclass(frozen=True, slots=True)
class Sent:
    message_id: uuid.UUID
    run_id: uuid.UUID | None
    admitted: bool
    refusal_reason: str | None
    steered: bool = False
    """The message joined the turn already working (`run_id`), instead of starting one."""
    queued: bool = False
    """The bot is finishing a turn for another agent: the message waits for it, and its
    turn starts as soon as that one ends (`interrupt_policy = queue`)."""


async def _resumed_in(
    uow: UnitOfWork, run_id: uuid.UUID | None
) -> tuple[uuid.UUID | None, dict[str, Any]]:
    """Where a turn resumed from a card goes on, and what it carries: the conversation
    the card's run was pinned to, and the request it was working on — so a helper or a
    project agent that parked for the person, once answered, finishes *that* work and
    its answer reaches whoever asked (D5), instead of starting over in the person's
    chat."""
    if run_id is None:
        return None, {}
    link = await uow.bots.run_link(run_id)
    if link is None:
        return None, {}
    extra: dict[str, Any] = {}
    if link.request_id is not None:
        extra["request_id"] = str(link.request_id)
        await RequestService.started(uow, link.request_id, None)
    return link.conversation_id, extra


class BotManager:
    def __init__(self, uow_factory: UnitOfWorkFactory, runs: RunService) -> None:
        self._uow = uow_factory
        self._runs = runs
        self._requests = RequestService(uow_factory)
        self._registrar = Registrar(uow_factory)

    async def ensure_organization(self, organization_id: OrganizationId, name: str) -> None:
        """The organization exists, and every live bot in it runs today's spec.

        The API calls this once per organization per process, so a spec change — the
        ceilings raised to fit `MAX_STEPS`, say — reaches the bots made before it on the
        API's first request after a deploy, helpers included. Without it they would keep
        the spec their actor was published with, for as long as they live.
        """
        await self._registrar.ensure_organization(organization_id, name)
        # The gallery's built-in templates, as this version of the code ships them.
        await GalleryService(self._uow).ensure_built_ins(organization_id)
        async with self._uow.transaction() as uow:
            for bot in await uow.bots.list_for(organization_id):
                try:
                    version = await refresh_bot_actor(
                        uow, organization_id, bot.actor_name, await chosen_for(uow, bot)
                    )
                except UnknownActorError:
                    # An actor that is not there to refresh is a bot every message to
                    # already says so; nothing to fix from here.
                    log.warning("bot.actor_missing", bot_id=str(bot.id), actor=bot.actor_name)
                    continue
                if version is not None:
                    log.info("bot.actor_refreshed", actor=bot.actor_name, version=version)

    async def set_model(self, bot: BotRow, model_id: uuid.UUID | None, effort: str | None) -> None:
        """Run a bot on the catalog model its person picked, at an effort — or, with
        None, let it choose for itself again. Its actor is republished with the pick's
        tiers in the same transaction, so the next turn is admitted on it; a turn
        already working finishes on the spec it was admitted with."""
        async with self._uow.transaction() as uow:
            await uow.bots.set_model(bot.id, model_id, effort)
            await self._refresh(uow, [bot.id])

    async def refresh_for_model(self, bot_ids: list[uuid.UUID]) -> None:
        """Bring bots up to date with a catalog model that changed or went: what their
        picked tiers say is frozen into their actors, so an edit reaches them only
        through a republish."""
        async with self._uow.transaction() as uow:
            await self._refresh(uow, bot_ids)

    async def _refresh(self, uow: UnitOfWork, bot_ids: list[uuid.UUID]) -> None:
        for bot_id in bot_ids:
            bot = await uow.bots.get(bot_id)
            if bot is None:
                continue
            try:
                await refresh_bot_actor(
                    uow, bot.organization_id, bot.actor_name, await chosen_for(uow, bot)
                )
            except UnknownActorError:
                log.warning("bot.actor_missing", bot_id=str(bot.id), actor=bot.actor_name)

    # --- lifecycle -------------------------------------------------------------------

    async def create(
        self,
        organization_id: OrganizationId,
        *,
        name: str,
        label: str = "",
        description: str = "",
        avatar: str = "",
        brief: BotBrief | None = None,
        duplicated_from: uuid.UUID | None = None,
        appearance: dict[str, Any] | None = None,
        owner_member_id: uuid.UUID | None = None,
        kind: str = "bot",
        project_id: uuid.UUID | None = None,
    ) -> BotRow:
        """`kind` `main` makes a main agent; `project_id` makes a project agent, in that
        project from the start (`domain.levels`). Not both: a main agent is above every
        project, in none."""
        if kind == "main" and project_id is not None:
            raise ValueError("a main agent works above projects, not in one")
        async with self._uow.transaction() as uow:
            row = await self._insert(
                uow,
                organization_id,
                name=name,
                label=label,
                description=description,
                avatar=avatar,
                brief=brief,
                duplicated_from=duplicated_from,
                appearance=appearance,
                brief_reason="Copied with the bot" if duplicated_from else "Written at creation",
                owner_member_id=owner_member_id,
                kind=kind,
            )
            if project_id is not None:
                await uow.bots.set_project(row.team_id, project_id)
                await uow.projects.touch(project_id)
                moved = await uow.bots.get(row.id)
                assert moved is not None
                row = moved
        log.info("bot.created", bot_id=str(row.id), actor=row.actor_name)
        return row

    async def _insert(
        self,
        uow: UnitOfWork,
        organization_id: OrganizationId,
        *,
        name: str,
        label: str,
        description: str,
        avatar: str,
        brief: BotBrief | None,
        duplicated_from: uuid.UUID | None,
        appearance: dict[str, Any] | None,
        brief_reason: str,
        owner_member_id: uuid.UUID | None = None,
        parent_bot_id: uuid.UUID | None = None,
        kind: str = "bot",
    ) -> BotRow:
        bot_id = uuid.uuid4()
        actor_name = actor_name_for(name, secrets.token_hex(3))
        # Actor and row in one transaction: a bot row pointing at an actor that failed
        # to publish would be a bot whose every message is refused for a reason nobody
        # can see. `publish_bot_actor` is the same path a helper takes, so a person's bot
        # and a bot's helper are the same kind of actor with the same delegation limits.
        await publish_bot_actor(uow, organization_id, actor_name)
        await uow.bots.create(
            bot_id,
            organization_id,
            actor_name=actor_name,
            name=name,
            label=label,
            description=description,
            avatar=avatar,
            duplicated_from=duplicated_from,
            appearance=appearance,
            owner_member_id=owner_member_id,
            parent_bot_id=parent_bot_id,
            kind=kind,
        )
        if brief is not None and not brief.is_empty():
            await write_brief(
                uow,
                bot_id,
                brief,
                revision=uuid.uuid4(),
                editor_kind="person",
                reason=brief_reason,
            )
        row = await uow.bots.get(bot_id)
        assert row is not None
        return row

    async def create_from_template(
        self,
        organization_id: OrganizationId,
        template: BotTemplate,
        *,
        name: str | None = None,
        keep_allows: bool = False,
        owner_member_id: uuid.UUID | None = None,
        skills_ready: bool = False,
        leave_out: LeaveOut | None = None,
        helpers: Sequence[BotTemplate] = (),
        kind: str = "bot",
        project_id: uuid.UUID | None = None,
    ) -> BotRow:
        """A new bot set up as a template says, after the checks a preview shows
        (`org.templates.preview`): allow rules only when `keep_allows`, every routine
        paused, every skill a draft unless `skills_ready` (the runtime's own catalogue
        only). `helpers` makes a team: each one a helper under the new bot, set up from
        its own template by the same rules. All of it or none of it — a bot without the
        routines, skills or helpers the person saw would be a different bot from the one
        they chose. `kind` and `project_id` place it as `create` does; its helpers join
        it at its level."""
        if kind == "main" and project_id is not None:
            raise ValueError("a main agent works above projects, not in one")
        shown = preview(
            template, keep_allows=keep_allows, skills_ready=skills_ready, leave_out=leave_out
        )
        team = [preview(h, keep_allows=keep_allows, skills_ready=skills_ready) for h in helpers]
        made = shown.template
        try:
            async with self._uow.transaction() as uow:
                row = await self._insert(
                    uow,
                    organization_id,
                    name=(name or made.name).strip()[:80] or made.name,
                    label=made.label,
                    description=made.description,
                    avatar=made.avatar,
                    brief=made.brief,
                    duplicated_from=None,
                    appearance=made.appearance.model_dump() if made.appearance else None,
                    brief_reason="From a template",
                    owner_member_id=owner_member_id,
                    kind=kind,
                )
                await self._set_up(uow, row, shown)
                for helper in team:
                    h = helper.template
                    helper_row = await self._insert(
                        uow,
                        organization_id,
                        name=h.name,
                        label=h.label,
                        description=h.description,
                        avatar=h.avatar,
                        brief=h.brief,
                        duplicated_from=None,
                        appearance=h.appearance.model_dump() if h.appearance else None,
                        brief_reason=f"From a template, as {row.name}'s helper",
                        owner_member_id=owner_member_id,
                        parent_bot_id=row.id,
                    )
                    await self._set_up(uow, helper_row, helper)
                if project_id is not None:
                    await uow.bots.set_project(row.team_id, project_id)
                    await uow.projects.touch(project_id)
        except (RoutineError, SkillError) as exc:
            raise TemplateError(str(exc)) from exc
        log.info(
            "bot.created", bot_id=str(row.id), actor=row.actor_name, template=True, team=len(team)
        )
        return await self.get(row.id)

    async def _set_up(self, uow: UnitOfWork, row: BotRow, shown: Preview) -> None:
        """A template's rules, routines and skills on a bot made from it, in its
        creation's transaction."""
        if shown.template.auto_review:
            await uow.bots.update(row.id, {"auto_review": True})
        for rule in shown.plan.rules:
            await uow.bots.put_rule(row.id, rule.action_type, rule.host, rule.decision)
        routines = RoutineService(self._uow)
        for spec in shown.plan.routines:
            await routines.insert(
                uow, row, spec, uuid.uuid4(), created_by_kind="person", created_by_bot_id=None
            )
        for skill in shown.plan.skills:
            await adopt_skill(
                uow, row.organization_id, row.id, skill.name, skill.body, status=skill.status
            )

    async def get(self, bot_id: uuid.UUID) -> BotRow:
        async with self._uow() as uow:
            row = await uow.bots.get(bot_id)
        if row is None:
            raise BotNotFoundError(str(bot_id))
        return row

    async def duplicate(
        self, bot_id: uuid.UUID, *, owner_member_id: uuid.UUID | None = None
    ) -> BotRow:
        """A copy for whoever asked — their own private bot, even of a team bot."""
        source = await self.get(bot_id)
        copy = await self.create(
            source.organization_id,
            name=f"{source.name} (copy)",
            label=source.label,
            description=source.description,
            avatar=source.avatar,
            brief=brief_of(source),
            duplicated_from=source.id,
            appearance=source.appearance,
            owner_member_id=owner_member_id,
        )
        async with self._uow.transaction() as uow:
            await uow.bots.copy_rules(source.id, copy.id)
            if source.auto_review:
                await uow.bots.update(copy.id, {"auto_review": True})
        return await self.get(copy.id)

    async def share(self, bot_id: uuid.UUID, visibility: str) -> BotRow:
        """Share a bot (and its helpers) with the team, or make it private again. Only a
        team's lead is shared — its helpers follow it."""
        bot = await self.get(bot_id)
        if bot.parent_bot_id is not None:
            raise ValueError(f"{bot.name} is a helper; share the bot that leads its team")
        if visibility not in ("private", "team"):
            raise ValueError("visibility must be private or team")
        async with self._uow.transaction() as uow:
            await uow.bots.set_visibility(bot.team_id, visibility)
        return await self.get(bot_id)

    async def update(self, bot_id: uuid.UUID, fields: dict[str, Any]) -> BotRow:
        await self.get(bot_id)
        async with self._uow.transaction() as uow:
            await uow.bots.update(bot_id, fields)
        return await self.get(bot_id)

    # --- the brief -------------------------------------------------------------------

    async def set_brief(
        self, bot_id: uuid.UUID, brief: BotBrief, *, reason: str = "", locked: bool | None = None
    ) -> BotRow:
        """The person edits a brief. A person may edit a locked brief — the lock is
        theirs — and may lock or unlock it."""
        bot = await self.get(bot_id)
        before = brief_of(bot)
        changed = brief_changes(before, brief)
        async with self._uow.transaction() as uow:
            if changed:
                await write_brief(
                    uow,
                    bot_id,
                    brief,
                    revision=uuid.uuid4(),
                    editor_kind="person",
                    reason=reason,
                    changed=changed,
                )
                await uow.bots.add_message(
                    uuid.uuid4(),
                    bot_id,
                    role="system",
                    content=f"You updated {bot.name}'s brief ({', '.join(changed)})"
                    + (f": {reason}" if reason else "."),
                    payload={"brief_changed": changed},
                )
            if locked is not None:
                await uow.bots.update(bot_id, {"brief_locked": locked})
        return await self.get(bot_id)

    async def restore_brief(self, bot_id: uuid.UUID, rev: int) -> BotRow:
        async with self._uow() as uow:
            revision = await uow.bots.brief_revision(bot_id, rev)
        if revision is None:
            raise LookupError(f"no revision {rev}")
        return await self.set_brief(
            bot_id, BotBrief.model_validate(revision.brief), reason=f"Restored revision {rev}"
        )

    # --- memory ----------------------------------------------------------------------

    async def add_memory(
        self, bot_id: uuid.UUID, *, content: str, kind: str, importance: int, pinned: bool
    ) -> uuid.UUID:
        await self.get(bot_id)
        async with self._uow.transaction() as uow:
            saved = await store_memory(
                uow,
                bot_id,
                new_id=uuid.uuid4(),
                content=content,
                kind=kind,
                importance=importance,
                pinned=pinned,
                source_kind="person",
                source_name="you",
            )
            if pinned:
                await uow.bots.update_memory(bot_id, saved.memory_id, {"pinned": True})
        return saved.memory_id

    async def edit_memory(
        self, bot_id: uuid.UUID, memory_id: uuid.UUID, fields: dict[str, Any]
    ) -> None:
        if "content" in fields:
            fields["content"] = clean_memory(str(fields["content"]))
        async with self._uow.transaction() as uow:
            if not await uow.bots.update_memory(bot_id, memory_id, fields):
                raise MemoryNotFoundError(str(memory_id))

    async def delete_memory(self, bot_id: uuid.UUID, memory_id: uuid.UUID) -> None:
        async with self._uow.transaction() as uow:
            if not await uow.bots.delete_memories(bot_id, [memory_id]):
                raise MemoryNotFoundError(str(memory_id))

    async def clear_memories(self, bot_id: uuid.UUID) -> int:
        async with self._uow.transaction() as uow:
            return await uow.bots.clear_memories(bot_id)

    async def delete(self, bot_id: uuid.UUID, *, with_helpers: bool) -> list[uuid.UUID]:
        """Delete a bot. Returns every bot id that was deleted.

        The person decides what happens to the helpers under it. `with_helpers` deletes
        the whole subtree; otherwise its direct helpers move up to its own parent (or
        to the top level) and keep working — nothing below a deleted bot is ever
        orphaned or deleted without being asked about.
        """
        bot = await self.get(bot_id)
        async with self._uow.transaction() as uow:
            doomed = [bot_id]
            if with_helpers:
                doomed += await uow.bots.descendants(bot_id)
            else:
                await uow.bots.reparent_children(bot_id, bot.parent_bot_id)
            for victim in doomed:
                await uow.bots.set_flags(victim, stop_requested=True)
                await uow.bots.soft_delete(victim)
                await uow.vault.forget_bot(victim)
                await uow.routines.delete_for_bot(victim)
                await uow.screenshots.delete_for_bot(victim)
            # A team's drive outlives any one member — helpers kept here keep it — but
            # not the last one: a project agent's goes to its project, anyone else's to
            # the trash rather than dropped, like the bots themselves.
            await close_or_hand_over(uow, bot)
        log.info("bot.deleted", bot_id=str(bot_id), with_helpers=with_helpers, count=len(doomed))
        return doomed

    async def mark_read(self, bot_id: uuid.UUID, unread: bool = False) -> None:
        async with self._uow.transaction() as uow:
            await uow.bots.set_flags(bot_id, unread=unread)

    async def stop(self, bot_id: uuid.UUID) -> None:
        await self.get(bot_id)
        async with self._uow.transaction() as uow:
            await uow.bots.set_flags(bot_id, stop_requested=True)
            # Stop means stop: a check-in the bot set itself would start it again later.
            await uow.groups.cancel_checks(bot_id, "you pressed Stop")

    # --- conversation ----------------------------------------------------------------

    async def send(
        self,
        bot_id: uuid.UUID,
        text: str,
        *,
        reply_to: uuid.UUID | None = None,
        payload: dict[str, Any] | None = None,
        run_input: dict[str, Any] | None = None,
    ) -> Sent:
        """A person's message: record it, and steer the turn working on their last one —
        or, when none is, start a run.

        **Steering.** A message that arrives while the bot works on its person's request
        is usually about that request — "I mean on Claude", "skip the PDFs" — and a
        fresh run, which knew nothing of the plan, the notes or what the bot had just
        done, read it with none of that. So it joins the running turn, which reads it
        at its next step (`graphs.bot_agent`). Decided under the bot row's lock, which
        the turn's end takes too (`BotService.settle_turn`): a turn that has closed is
        never steered, and a turn that has not will see the message. Stop pressed, or a
        message carrying more than who sent it, still starts a turn of its own.

        `payload` rides on the message (what the conversation shows about it) and
        `run_input` on the run — a demonstration's message carries its recording in both,
        so the chat can label it and the turn can tie the skill it writes to it."""
        bot = await self.get(bot_id)
        message_id = uuid.uuid4()
        extra = dict(run_input or {})
        async with self._uow.transaction() as uow:
            locked = await uow.bots.lock(bot_id)
            steer = (
                locked is not None
                and await self._steerable(uow, locked)
                and steerable({"turn": locked.turn, **extra})
            )
            question = await uow.bots.unanswered_question(bot_id)
            await uow.bots.add_message(
                message_id, bot_id, role="user", content=text, reply_to=reply_to, payload=payload
            )
            asked_for = (question.payload.get("request_id") if question else None) or None
            if asked_for and question is not None and not steer:
                # The answer to a question the bot asked for another agent (`ask_me`):
                # the turn it starts carries that request on, and its reply goes back.
                extra["request_id"] = str(asked_for)
            if not steer and locked is not None and await self._for_an_agent(uow, locked):
                # It is doing a turn for another agent (A2). By default the person's
                # message waits for it — superseding it lost the other agent's answer —
                # and starts the moment that turn ends; `interrupt` re-queues the
                # agent's request instead, so it is done after, not dropped.
                if (await settings_for(uow, locked)).interrupt_policy == "queue":
                    await uow.groups.add_wake(
                        wake_id("person", message_id),
                        bot_id,
                        kind="person",
                        hops=0,
                        message_id=message_id,
                    )
                    await uow.bots.acknowledge_runs(bot_id)
                    await attention_refresh(uow, bot_id)
                    log.info("bots.queued_behind_peer", bot_id=str(bot_id))
                    return Sent(
                        message_id=message_id,
                        run_id=None,
                        admitted=True,
                        refusal_reason=None,
                        queued=True,
                    )
                await self._requests.interrupt(uow, bot_id)
            here = await uow.bots.current_chat(bot_id)
            # The person is talking to it: what it failed at before has been seen.
            await uow.bots.acknowledge_runs(bot_id)
            if steer:
                assert locked is not None
                await uow.bots.touch(bot_id)
            else:
                # A new instruction makes anything still waiting for approval in this
                # chat moot; the bot will re-propose it if it still applies. A card it
                # asked for while working for another agent stays (D8).
                await uow.bots.expire_pending(bot_id, here)
                await uow.vault.expire_requests(bot_id, here)
                turn = await uow.bots.bump_turn(bot_id)
                if steerable({"bot_id": str(bot_id), "turn": turn, **extra}):
                    # Open from the start: a second message sent before the run's first
                    # step joins it rather than superseding a run that never began.
                    await uow.bots.set_steer_turn(bot_id, turn)
            await attention_refresh(uow, bot_id)
        if steer:
            assert locked is not None
            log.info("bots.steered", bot_id=str(bot_id), turn=locked.turn)
            return Sent(
                message_id=message_id,
                run_id=locked.last_run_id,
                admitted=True,
                refusal_reason=None,
                steered=True,
            )
        return await self._start(
            bot,
            turn,
            key=f"bot:{bot_id}:msg:{message_id}",
            extra=extra,
            anchor=message_id,
        )

    async def resume(self, bot_id: uuid.UUID, message_id: uuid.UUID) -> Sent:
        """Continue or Retry on a message that ended a turn (F1) — what typing
        "continue" did, in that message's conversation, with one press.

        The turn reads the conversation, which holds the stopped turn's plan and notes in
        its last message, so it picks up rather than starting over. A turn that stopped
        while working on another agent's request retries the request instead; a missed
        calendar start runs the event's task now."""
        bot = await self.get(bot_id)
        async with self._uow.transaction() as uow:
            said = await uow.bots.get_message(message_id)
            resume = dict((said.payload if said else {}).get("resume") or {})
            if said is None or said.bot_id != bot_id or not resume:
                raise PendingNotFoundError(f"nothing to resume at {message_id}")
            if not await uow.bots.resolve_message(message_id, "resumed"):
                raise PendingNotFoundError(f"{message_id} was already resumed")
            where = said.conversation_id or await uow.bots.current_chat(bot_id)
            link = (
                await uow.bots.run_link(uuid.UUID(str(resume["run_id"])))
                if resume.get("run_id")
                else None
            )
            request = await uow.requests.get(link.request_id) if link and link.request_id else None
            extra: dict[str, Any] = {}
            if resume.get("kind") == "missed" and resume.get("task"):
                extra["event_task"] = str(resume["task"])
            note_id = uuid.uuid5(message_id, "resume")
            retry = request is not None and request.state in ("dropped", "failed", "cancelled")
            if not retry:
                await uow.bots.add_message(
                    note_id,
                    bot_id,
                    role="user",
                    content="Continue where you left off."
                    if resume.get("kind") != "missed"
                    else "Do it now.",
                    payload={"resume_of": str(message_id)},
                    conversation_id=where,
                )
            await uow.bots.acknowledge_runs(bot_id)
            turn = bot.turn if retry else await uow.bots.bump_turn(bot_id)
            await attention_refresh(uow, bot_id)
        if retry:
            assert request is not None
            await self._requests.retry(request.id)
            return Sent(
                message_id=note_id, run_id=None, admitted=True, refusal_reason=None, queued=True
            )
        if request is not None and request.open:
            extra["request_id"] = str(request.id)
        return await self._start(
            bot,
            turn,
            key=f"bot:{bot_id}:resume:{message_id}",
            extra=extra,
            anchor=note_id,
            conversation=where,
        )

    async def checks(self, bot_id: uuid.UUID) -> list[WakeRow]:
        """The bot's check-ins still to come (B4)."""
        await self.get(bot_id)
        async with self._uow() as uow:
            return await uow.groups.checks(bot_id)

    async def cancel_check(self, bot_id: uuid.UUID, wake_id_: uuid.UUID) -> bool:
        async with self._uow.transaction() as uow:
            found = await uow.groups.get_wake(wake_id_)
            if found is None or found.bot_id != bot_id or found.kind != "check":
                return False
            return await uow.groups.cancel_wake(wake_id_, "you cancelled it")

    @staticmethod
    async def _for_an_agent(uow: UnitOfWork, bot: BotRow) -> bool:
        """The bot's live turn is in a thread with another agent."""
        if bot.last_run_id is None or bot.working_conversation_id is None:
            return False
        run = await uow.runs.get(RunId(bot.last_run_id))
        if run is None or RunStatus(run.status) not in LIVE_RUN_STATUSES:
            return False
        where = await uow.bots.get_conversation(bot.working_conversation_id)
        return where is not None and where.kind == "peer"

    async def interrupt(self, bot_id: uuid.UUID) -> Sent | None:
        """ "Stop it and answer me": the turn the bot is doing for another agent is
        superseded, that agent's request goes back in the queue (not lost), and the
        person's waiting message starts now. None when nothing was waiting."""
        await self.get(bot_id)
        async with self._uow.transaction() as uow:
            waiting = await uow.groups.person_messages_waiting(bot_id)
            claimed = bool(waiting) and await uow.groups.claim_wake(waiting[0].id)
            if claimed:
                # Only when the person's message is really taking its place: with
                # nothing waiting, the turn keeps working on the request, and
                # re-queueing it would deliver it a second time.
                await self._requests.interrupt(uow, bot_id)
        if not claimed:
            return None
        sent = await self.start_wake(waiting[0])
        async with self._uow.transaction() as uow:
            await uow.groups.finish_wake(
                waiting[0].id,
                status="started" if sent.admitted else "skipped",
                run_id=sent.run_id,
                detail="the person asked it to stop and answer",
            )
        return sent

    @staticmethod
    async def _steerable(uow: UnitOfWork, bot: BotRow) -> bool:
        """The bot's current turn is open for steering and its run is still working — in
        the chat the person is writing in: a message from a new chat starts its own turn."""
        if bot.stop_requested or bot.steer_turn != bot.turn or bot.last_run_id is None:
            return False
        if bot.working_conversation_id not in (None, bot.conversation_id):
            return False
        run = await uow.runs.get(RunId(bot.last_run_id))
        return run is not None and RunStatus(run.status) in LIVE_RUN_STATUSES

    async def decide(self, bot_id: uuid.UUID, pending_id: uuid.UUID, decision: str) -> Sent:
        """Allow once, always allow, or deny a parked action — then resume the bot.

        Deny resumes too: the bot is told the action was refused and has to find
        another way or ask, rather than sitting in a conversation that silently ended.
        """
        bot = await self.get(bot_id)
        if decision not in ("once", "always", "deny"):
            raise ValueError("decision must be once, always or deny")
        async with self._uow.transaction() as uow:
            pending = await uow.bots.get_pending(pending_id)
            if pending is None or pending.bot_id != bot_id:
                raise PendingNotFoundError(str(pending_id))
            status = "denied" if decision == "deny" else "allowed"
            won = await uow.bots.decide_pending(
                pending_id, status=status, scope=None if decision == "deny" else decision
            )
            if not won:
                raise PendingNotFoundError(f"{pending_id} was already decided")
            if decision == "always":
                # A command names its own rule kind — the sandbox's or the person's
                # machine's, two different permissions — and no host.
                action_type = str(pending.action.get("rule") or pending.action.get("type", "*"))
                host = str(
                    pending.action.get("host") or host_of(str(pending.action.get("page_url", "")))
                )
                await uow.bots.put_rule(bot_id, action_type, host, "allow")
            label = {"once": "Allowed once", "always": "Always allowed", "deny": "Denied"}[decision]
            note_id = uuid.uuid4()
            # The note goes where the card was, which is where the turn resumes.
            await uow.bots.add_message(
                note_id,
                bot_id,
                role="system",
                content=label,
                payload={"pending_id": str(pending_id), "decision": decision},
                conversation_id=await uow.bots.run_conversation(pending.run_id)
                if pending.run_id
                else None,
            )
            turn = await uow.bots.bump_turn(bot_id)
            where, extra = await _resumed_in(uow, pending.run_id)
            extra["resume_pending_id"] = str(pending_id)
            await attention_refresh(uow, bot_id)
        return await self._start(
            bot,
            turn,
            key=f"bot:{bot_id}:pending:{pending_id}",
            extra=extra,
            anchor=note_id,
            conversation=where,
        )

    # --- sign-in details --------------------------------------------------------------

    async def submit_credentials(
        self,
        bot_id: uuid.UUID,
        request_id: uuid.UUID,
        values: dict[str, str],
        *,
        save: bool,
        vault: Vault,
    ) -> Sent:
        """The person filled in a credential card. Seal it, then resume the bot.

        One transaction: the vault entry, the card marked answered (conditionally, so
        a double submit loses rather than fills twice) and the line in the chat that
        says it happened — without the values, which exist from here on only as
        ciphertext and in the page they are typed into.
        """
        bot = await self.get(bot_id)
        async with self._uow.transaction() as uow:
            request = await uow.vault.get_request(request_id)
            if request is None or request.bot_id != bot_id or request.status != "pending":
                raise CredentialRequestNotFoundError(str(request_id))
            fields = [CredentialField.from_dict(f) for f in request.fields]
            asked = [f for f, raw in zip(fields, request.fields, strict=True) if raw.get("ask")]
            clean: dict[str, str] = {}
            for f in asked:
                value = values.get(f.key, "")
                if f.kind != "text" and not value.strip():
                    raise CredentialInputError(f"{f.label} is required")
                problem = check_value(f.kind, value) if value else None
                if problem:
                    raise CredentialInputError(f"{f.label} {problem}")
                if value:
                    clean[f.key] = (
                        value.strip() if f.kind in ("email", "username", "otp") else value
                    )
            sealed = await vault.submit(
                uow,
                bot.organization_id,
                bot_id=bot_id,
                host=request.host,
                fields=fields,
                submitted=clean,
                save=save,
                profile=computer_profile(bot),
            )
            clean.clear()
            if not await uow.vault.decide_request(
                request_id,
                status="submitted",
                entry_ids=[sealed.once_id],
                saved=sealed.saved_id is not None,
            ):
                raise CredentialRequestNotFoundError(f"{request_id} was already answered")
            note_id = uuid.uuid4()
            await uow.bots.add_message(
                note_id,
                bot_id,
                role="system",
                content=(
                    f"You entered your details for {request.host} securely"
                    + (" and saved them to the vault." if sealed.saved_id else ".")
                ),
                payload={
                    "credential_request_id": str(request_id),
                    "decision": "submitted",
                    "saved": sealed.saved_id is not None,
                },
            )
            turn = await uow.bots.bump_turn(bot_id)
            where, extra = await _resumed_in(uow, request.run_id)
            extra["resume_credentials_id"] = str(request_id)
            await attention_refresh(uow, bot_id)
        return await self._start(
            bot,
            turn,
            key=f"bot:{bot_id}:creds:{request_id}",
            extra=extra,
            anchor=note_id,
            conversation=where,
        )

    async def use_saved_login(
        self, bot_id: uuid.UUID, request_id: uuid.UUID, entry_id: uuid.UUID
    ) -> Sent:
        """The person picked a saved login on the card instead of typing one."""
        bot = await self.get(bot_id)
        async with self._uow.transaction() as uow:
            request = await uow.vault.get_request(request_id)
            entry = await uow.vault.get_entry(entry_id)
            if request is None or request.bot_id != bot_id or request.status != "pending":
                raise CredentialRequestNotFoundError(str(request_id))
            if (
                entry is None
                or entry.kind != "saved"
                or entry.organization_id != bot.organization_id
                # A teammate's saved login is theirs: only one saved in this bot's profile.
                or entry.profile != computer_profile(bot)
                or not same_site(entry.host, request.host)
            ):
                raise CredentialInputError(f"that is not a saved login for {request.host}")
            if not await uow.vault.decide_request(
                request_id, status="submitted", entry_ids=[entry_id], saved=True
            ):
                raise CredentialRequestNotFoundError(f"{request_id} was already answered")
            note_id = uuid.uuid4()
            await uow.bots.add_message(
                note_id,
                bot_id,
                role="system",
                content=f"You chose your saved login {entry.label} for {request.host}.",
                payload={
                    "credential_request_id": str(request_id),
                    "decision": "saved",
                    "saved": True,
                },
            )
            turn = await uow.bots.bump_turn(bot_id)
            where, extra = await _resumed_in(uow, request.run_id)
            extra["resume_credentials_id"] = str(request_id)
            await attention_refresh(uow, bot_id)
        return await self._start(
            bot,
            turn,
            key=f"bot:{bot_id}:creds:{request_id}",
            extra=extra,
            anchor=note_id,
            conversation=where,
        )

    async def cancel_credentials(self, bot_id: uuid.UUID, request_id: uuid.UUID) -> Sent:
        """ "Not now" — the bot is resumed and told, so it carries on without signing in
        rather than sitting in a conversation that silently stopped."""
        bot = await self.get(bot_id)
        async with self._uow.transaction() as uow:
            request = await uow.vault.get_request(request_id)
            if request is None or request.bot_id != bot_id:
                raise CredentialRequestNotFoundError(str(request_id))
            if not await uow.vault.decide_request(request_id, status="cancelled"):
                raise CredentialRequestNotFoundError(f"{request_id} was already answered")
            note_id = uuid.uuid4()
            await uow.bots.add_message(
                note_id,
                bot_id,
                role="system",
                content=f"You chose not to sign in to {request.host}.",
                payload={"credential_request_id": str(request_id), "decision": "cancelled"},
            )
            turn = await uow.bots.bump_turn(bot_id)
            where, extra = await _resumed_in(uow, request.run_id)
            extra["resume_credentials_id"] = str(request_id)
            await attention_refresh(uow, bot_id)
        return await self._start(
            bot,
            turn,
            key=f"bot:{bot_id}:creds:{request_id}",
            extra=extra,
            anchor=note_id,
            conversation=where,
        )

    # --- routines --------------------------------------------------------------------

    async def busy(self, bot: BotRow, *, person: bool = False) -> str | None:
        """Why a routine must wait for this bot, or `None` when it may start.

        Working is one reason. The other two are a card waiting on the person — an
        approval or a credential request — because a new turn expires both, and a
        routine that quietly cancelled the question the person was about to answer
        would be worse than a routine that ran late.
        """
        async with self._uow() as uow:
            if bot.last_run_id is not None:
                run = await uow.runs.get(RunId(bot.last_run_id))
                if run is not None and RunStatus(run.status) in LIVE_RUN_STATUSES:
                    return "working"
            if await uow.bots.live_pending(bot.id):
                return "waiting for an approval"
            if await uow.vault.live_requests(bot.id):
                return "waiting for sign-in details"
            if not person and (await spend_of(uow, bot)).held:
                # L7: past its budget, nothing an agent, a check-in or a routine starts
                # runs; the person's own messages still do (`person=True`).
                return "over its budget"
        return None

    async def fire_routine(
        self, routine: RoutineRow, fire: RoutineRunRow, *, interrupt: bool = False
    ) -> Sent:
        """Start the turn a routine's firing asks for.

        The instruction becomes a person-side message carrying the routine's name, so
        the conversation reads as what happened: the routine asked, the bot answered.
        `interrupt` is a person's test run — pressed by someone at the screen, so it
        supersedes like a message does; a scheduled or event firing never does.
        """
        bot = await self.get(routine.bot_id)
        content = routine_message(
            name=routine.name,
            instruction=routine.instruction,
            trigger=fire.trigger,
            inputs=routine.inputs,
            output=routine.output,
            when_missing=routine.when_missing,
            approval=routine.approval,
            scheduled_for=fire.scheduled_for,
            timezone=routine.timezone,
            event=fire.event or None,
        )
        message_id = uuid.uuid5(fire.id, "message")
        async with self._uow.transaction() as uow:
            await uow.bots.add_message(
                message_id,
                bot.id,
                role="user",
                content=content,
                payload={
                    "routine_id": str(routine.id),
                    "routine": routine.name,
                    "trigger": fire.trigger,
                    "fire_id": str(fire.id),
                },
            )
            if interrupt:
                here = await uow.bots.current_chat(bot.id)
                await uow.bots.expire_pending(bot.id, here)
                await uow.vault.expire_requests(bot.id, here)
            turn = await uow.bots.bump_turn(bot.id)
        return await self._start(
            bot,
            turn,
            key=f"bot:{bot.id}:routine:{fire.id}",
            extra={
                "routine_id": str(routine.id),
                "routine": routine.name,
                "fire_id": str(fire.id),
                "trigger": fire.trigger,
                "drafts_only": routine.approval == "drafts" or fire.trigger == "test",
            },
            anchor=message_id,
            priority=ROUTINE_PRIORITY,
        )

    async def test_routine(self, routine: RoutineRow) -> tuple[uuid.UUID, Sent]:
        """A person's "Test run": now, drafts only, recorded in the routine's history."""
        fire_row_id = uuid.uuid4()
        async with self._uow.transaction() as uow:
            await uow.routines.add_run(
                fire_row_id,
                routine_id=routine.id,
                bot_id=routine.bot_id,
                trigger="test",
                status="started",
            )
            fire = await uow.routines.get_run(fire_row_id)
        assert fire is not None
        sent = await self.fire_routine(routine, fire, interrupt=True)
        async with self._uow.transaction() as uow:
            await uow.routines.finish_run(
                fire_row_id,
                status="started" if sent.admitted else "refused",
                run_id=sent.run_id,
                detail=sent.refusal_reason or "",
            )
            await uow.routines.note_fired(routine.id)
        return fire_row_id, sent

    # --- groups and deliveries ----------------------------------------------------------

    async def post_group(
        self,
        group: GroupRow,
        text: str,
        *,
        thread_root: uuid.UUID | None = None,
    ) -> tuple[uuid.UUID, list[Sent]]:
        """A person's message in a group: the bots it is for start on it now — whom it
        names, with an @ or as one names a person; all of them, said to everyone; the one
        whose job it is about; or, with nothing to go on, the lead (`domain.groups.route`).

        It is the person's instruction, so it starts like a message does — superseding
        what those bots were doing — rather than waiting in the queue a bot's message
        to a bot waits in. Each bot's own chat says where it went.
        """
        message_id = uuid.uuid4()
        async with self._uow.transaction() as uow:
            await uow.groups.add_message(
                message_id,
                group.id,
                author_kind="person",
                author_bot_id=None,
                author_name="you",
                content=text,
                thread_root=thread_root,
            )
            members = [Member(b, n, label) for b, n, label in await uow.groups.members(group.id)]
            routed = route(text, members, lead=group.lead_bot_id)
            named = routed.to
            await uow.groups.touch(group.id, unread=False)
        names = {m.bot_id: m.name for m in members}
        # Each bot is told who else this went to, so it answers for itself alone.
        addressed = [names[b] for b in named if b in names]
        sent: list[Sent] = []
        for bot_id in named:
            bot = await self.get(bot_id)
            async with self._uow.transaction() as uow:
                await uow.bots.add_message(
                    uuid.uuid4(),
                    bot.id,
                    role="system",
                    content=f"Working on your message in the group “{group.name}”.",
                    payload={"group_id": str(group.id), "group_name": group.name},
                )
                # A group post never expires a card the bot is waiting on elsewhere: the
                # person may be about to answer it (D8).
                turn = await uow.bots.bump_turn(bot.id)
            sent.append(
                await self._start(
                    bot,
                    turn,
                    key=f"bot:{bot.id}:group:{message_id}",
                    extra={
                        "group_id": str(group.id),
                        "group_message_id": str(message_id),
                        "thread_root": str(thread_root) if thread_root else None,
                        "hops": 0,
                        "addressed": addressed,
                        "routed": routed.how,
                    },
                    anchor=message_id,
                )
            )
        return message_id, sent

    async def start_wake(self, wake: WakeRow) -> Sent:
        """Start the turn a queued delivery asks for: a group's message that named this
        bot, a message another bot sent it (already in its conversation), or a check-in
        the bot set itself, whose task rides on the run's input rather than into the
        conversation — forty quiet looks at an inbox are not forty things anyone said."""
        bot = await self.get(wake.bot_id)
        if wake.kind == "person":
            return await self._start_queued_message(bot, wake)
        async with self._uow.transaction() as uow:
            turn = await uow.bots.bump_turn(bot.id)
            # Another agent's message is answered in the thread it landed in; an answer
            # to the bot's own message, in the chat it asked from.
            conversation = (
                await uow.bots.message_conversation(wake.message_id) if wake.message_id else None
            )
        if wake.kind == "event":
            # An event the agent attends, starting: its task rides on the run's input, like
            # a check-in's (`runtime.calendar`).
            return await self._start(
                bot,
                turn,
                key=f"bot:{bot.id}:wake:{wake.id}",
                extra={"wake_id": str(wake.id), "event_task": wake.task},
                anchor=wake.id,
                priority=ROUTINE_PRIORITY,
            )
        if wake.kind == "check":
            return await self._start(
                bot,
                turn,
                key=f"bot:{bot.id}:wake:{wake.id}",
                extra={
                    "wake_id": str(wake.id),
                    "check_task": wake.task,
                    "check_count": wake.hops,
                    "check_set_at": wake.created_at.isoformat(),
                },
                anchor=wake.id,
                priority=ROUTINE_PRIORITY,
            )
        # The request it delivers moves to `working` as the run starts (`_start`).
        sent = await self._start(
            bot,
            turn,
            key=f"bot:{bot.id}:wake:{wake.id}",
            extra={
                "wake_id": str(wake.id),
                "request_id": str(wake.request_id) if wake.request_id else None,
                "hops": wake.hops,
                "group_id": str(wake.group_id) if wake.group_id else None,
                "group_message_id": str(wake.group_message_id) if wake.group_message_id else None,
                "thread_root": str(wake.thread_root) if wake.thread_root else None,
                "from_bot_id": str(wake.from_bot_id) if wake.from_bot_id else None,
                "handoff": wake.handoff,
            },
            anchor=wake.message_id or wake.group_message_id or wake.id,
            priority=ROUTINE_PRIORITY,
            conversation=conversation,
        )
        return sent

    async def _start_queued_message(self, bot: BotRow, wake: WakeRow) -> Sent:
        """A person's message that waited for a turn done for another agent: now it is
        an ordinary message turn, in the chat it was sent in."""
        assert wake.message_id is not None
        async with self._uow.transaction() as uow:
            said = await uow.bots.get_message(wake.message_id)
            where = said.conversation_id if said else await uow.bots.current_chat(bot.id)
            await uow.bots.expire_pending(bot.id, where)
            await uow.vault.expire_requests(bot.id, where)
            turn = await uow.bots.bump_turn(bot.id)
            sender = dict((said.payload if said else {}).get("from") or {})
            extra: dict[str, Any] = {}
            if sender.get("member_id"):
                extra["member_id"] = sender["member_id"]
            if said is not None and said.payload.get("voice"):
                extra["voice"] = True
            if wake.request_id is not None:
                extra["request_id"] = str(wake.request_id)
            if wake.task.startswith("outage_retry:"):
                # The turn an outage stopped, trying again by itself (L2): it carries the
                # request it was on, and how many tries it has had.
                extra["outage_attempt"] = int(wake.task.split(":", 1)[1])
                link = await uow.bots.run_link(said.run_id) if said and said.run_id else None
                if link is not None and link.request_id is not None:
                    extra["request_id"] = str(link.request_id)
            if steerable({"bot_id": str(bot.id), "turn": turn, **extra}):
                await uow.bots.set_steer_turn(bot.id, turn)
        return await self._start(
            bot,
            turn,
            key=f"bot:{bot.id}:msg:{wake.message_id}",
            extra=extra,
            anchor=wake.message_id,
            conversation=where,
        )

    async def _start(
        self,
        bot: BotRow,
        turn: int,
        *,
        key: str,
        extra: dict[str, Any],
        anchor: uuid.UUID,
        priority: int = BOT_TURN_PRIORITY,
        conversation: uuid.UUID | None = None,
    ) -> Sent:
        """Start a turn, in `conversation` — by default its person's current chat.

        The run is pinned to that conversation (`bot_run_links`, migration 083): what it
        says lands there and what it reads as the conversation so far is that one's alone,
        even if the person opens another chat, or another turn starts, while it works.
        `working_conversation_id` only says where the bot is busy now."""
        async with self._uow.transaction() as uow:
            where = conversation or await uow.bots.current_chat(bot.id)
            await uow.bots.set_working(bot.id, where)
        result = await self._runs.start_run(
            StartRunRequest(
                organization_id=bot.organization_id,
                actor_name=bot.actor_name,
                input={"bot_id": str(bot.id), "turn": turn, "conversation_id": str(where), **extra},
                idempotency_key=key,
                priority=priority,
            )
        )
        async with self._uow.transaction() as uow:
            await uow.bots.link_run(
                result.run_id,
                bot.id,
                where,
                request_id=uuid.UUID(str(extra["request_id"])) if extra.get("request_id") else None,
                source=source_of(extra),
            )
            if extra.get("request_id") and result.admitted:
                await RequestService.started(
                    uow, uuid.UUID(str(extra["request_id"])), result.run_id
                )
            await uow.bots.set_flags(bot.id, last_run_id=result.run_id)
            if not result.admitted:
                await uow.bots.add_message(
                    uuid.uuid4(),
                    bot.id,
                    role="error",
                    content=(
                        "I couldn't start working on that: "
                        f"{result.refusal_reason or 'the run was refused'}."
                    ),
                    run_id=result.run_id,
                    conversation_id=where,
                )
                await uow.bots.set_flags(bot.id, needs_attention=True, unread=True)
        return Sent(
            message_id=anchor,
            run_id=result.run_id,
            admitted=result.admitted,
            refusal_reason=result.refusal_reason,
        )
