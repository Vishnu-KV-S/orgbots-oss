"""Push subscriptions, the notification outbox and the VAPID key. See migration 050;
mutes and Live Activity tokens, migration 080."""

from __future__ import annotations

import datetime as dt
import uuid
from dataclasses import dataclass

from sqlalchemy import text
from sqlalchemy.ext.asyncio import AsyncSession


@dataclass(frozen=True, slots=True)
class SubscriptionRow:
    id: uuid.UUID
    organization_id: uuid.UUID
    endpoint: str
    p256dh: str
    auth: str
    failures: int
    member_id: uuid.UUID | None = None
    level: str = "all"
    """How much this device hears: all | waiting | needed (migration 082)."""


@dataclass(frozen=True, slots=True)
class LiveTokenRow:
    """A phone's Live Activity token (`live_activity_tokens`), with its Firebase endpoint."""

    subscription_id: uuid.UUID
    endpoint: str
    kind: str
    bot_id: uuid.UUID | None
    purpose: str
    token: str
    updated_at: dt.datetime | None = None


NOBODY = uuid.UUID(int=0)
"""Who a row is for in a runtime without members: compared as `COALESCE(member, NOBODY)`."""

URGENT_KINDS = ("approval", "sign_in", "question")
"""Notes that mean an agent is waiting on the person: a Live Activity, and the badge."""

LEVELS = ("all", "waiting", "needed")
"""How much a device hears (`push_subscriptions.level`)."""

WAITING_FOR = dt.timedelta(minutes=30)
"""A person who messaged an agent this lately is waiting for its answer."""


@dataclass(frozen=True, slots=True)
class NotificationRow:
    id: uuid.UUID
    organization_id: uuid.UUID
    bot_id: uuid.UUID | None
    kind: str
    title: str
    body: str
    url: str
    created_at: dt.datetime
    member_id: uuid.UUID | None = None
    promotional: bool = False
    """A promotion (a platform broadcast marked so): only devices that opted in hear it."""


@dataclass(frozen=True, slots=True)
class PushKeyRow:
    public_key: str
    key_id: str
    nonce: bytes
    ciphertext: bytes


class PushRepository:
    def __init__(self, session: AsyncSession) -> None:
        self._s = session

    # --- subscriptions -------------------------------------------------------------------

    async def subscribe(
        self,
        organization_id: uuid.UUID,
        endpoint: str,
        p256dh: str,
        auth: str,
        user_agent: str,
        member_id: uuid.UUID | None = None,
    ) -> None:
        """A device subscribing again (another member signed in on it) becomes theirs."""
        await self._s.execute(
            text(
                """
                INSERT INTO push_subscriptions (id, organization_id, endpoint, p256dh, auth,
                                                user_agent, member_id)
                VALUES (:id, :org, :endpoint, :p256dh, :auth, :ua, :member)
                ON CONFLICT (endpoint) DO UPDATE
                   SET organization_id = EXCLUDED.organization_id, p256dh = EXCLUDED.p256dh,
                       auth = EXCLUDED.auth, user_agent = EXCLUDED.user_agent, failures = 0,
                       member_id = EXCLUDED.member_id
                """
            ),
            {
                "id": uuid.uuid4(),
                "member": member_id,
                "org": organization_id,
                "endpoint": endpoint,
                "p256dh": p256dh,
                "auth": auth,
                "ua": user_agent[:300],
            },
        )

    async def unsubscribe(
        self, organization_id: uuid.UUID, endpoint: str, member_id: uuid.UUID | None = None
    ) -> None:
        """With `member_id`, only that member's device: one member cannot turn off another's."""
        await self._s.execute(
            text(
                "DELETE FROM push_subscriptions WHERE organization_id = :org AND endpoint = :e "
                "AND (CAST(:member AS uuid) IS NULL OR member_id = :member)"
            ),
            {"org": organization_id, "e": endpoint, "member": member_id},
        )

    async def subscriptions(
        self,
        organization_id: uuid.UUID,
        member_id: uuid.UUID | None = None,
        *,
        bot_id: uuid.UUID | None = None,
        promotional: bool = False,
    ) -> list[SubscriptionRow]:
        """The organization's devices — or, with `member_id`, only that member's. With
        `bot_id`, not the devices of anyone who muted that agent; `promotional`, only the
        devices that opted in to promotions."""
        rows = (
            await self._s.execute(
                text(
                    "SELECT s.id, s.organization_id, s.endpoint, s.p256dh, s.auth, s.failures, "
                    "s.member_id, s.level FROM push_subscriptions s WHERE s.organization_id = :org "
                    "AND (CAST(:member AS uuid) IS NULL OR s.member_id = :member) "
                    "AND (CAST(:bot AS uuid) IS NULL OR NOT EXISTS ("
                    "  SELECT 1 FROM push_mutes m WHERE m.bot_id = :bot"
                    "  AND COALESCE(m.member_id, :nobody) = COALESCE(s.member_id, :nobody))) "
                    "AND (NOT :promo OR s.promotions)"
                ),
                {
                    "org": organization_id,
                    "member": member_id,
                    "bot": bot_id,
                    "nobody": NOBODY,
                    "promo": promotional,
                },
            )
        ).all()
        return [
            SubscriptionRow(
                r.id,
                r.organization_id,
                r.endpoint,
                r.p256dh,
                r.auth,
                r.failures,
                r.member_id,
                r.level,
            )
            for r in rows
        ]

    async def reach(
        self, organization_id: uuid.UUID | None = None, *, promotional: bool = False
    ) -> tuple[list[uuid.UUID], int]:
        """The organizations with at least one device that can be pushed to (or just this
        one), and how many devices that is: who a broadcast reaches. A promotional one
        reaches only the devices that opted in."""
        rows = (
            await self._s.execute(
                text(
                    "SELECT organization_id, count(*) AS n FROM push_subscriptions "
                    "WHERE (CAST(:org AS uuid) IS NULL OR organization_id = :org) "
                    "AND (NOT :promo OR promotions) "
                    "GROUP BY organization_id"
                ),
                {"org": organization_id, "promo": promotional},
            )
        ).all()
        return [r.organization_id for r in rows], sum(int(r.n) for r in rows)

    async def by_endpoint(
        self, organization_id: uuid.UUID, endpoint: str
    ) -> SubscriptionRow | None:
        r = (
            await self._s.execute(
                text(
                    "SELECT id, organization_id, endpoint, p256dh, auth, failures, member_id "
                    "FROM push_subscriptions WHERE organization_id = :org AND endpoint = :e"
                ),
                {"org": organization_id, "e": endpoint},
            )
        ).first()
        if r is None:
            return None
        return SubscriptionRow(
            r.id, r.organization_id, r.endpoint, r.p256dh, r.auth, r.failures, r.member_id
        )

    # --- what a person hears ---------------------------------------------------------------

    async def set_level(self, subscription_id: uuid.UUID, level: str) -> None:
        """How much this device hears (one of `LEVELS`)."""
        if level not in LEVELS:
            raise ValueError(f"no such level: {level}")
        await self._s.execute(
            text("UPDATE push_subscriptions SET level = :level WHERE id = :id"),
            {"id": subscription_id, "level": level},
        )

    async def person_waiting(self, bot_id: uuid.UUID, now: dt.datetime) -> bool:
        """Someone messaged this agent lately (`WAITING_FOR`): its reply is awaited."""
        return bool(
            (
                await self._s.execute(
                    text(
                        "SELECT EXISTS (SELECT 1 FROM bot_messages WHERE bot_id = :bot "
                        "AND role = 'user' AND created_at > :since)"
                    ),
                    {"bot": bot_id, "since": now - WAITING_FOR},
                )
            ).scalar_one()
        )

    async def set_promotions(self, subscription_id: uuid.UUID, on: bool) -> None:
        """This device opted in to announcements and offers (or out)."""
        await self._s.execute(
            text("UPDATE push_subscriptions SET promotions = :on WHERE id = :id"),
            {"id": subscription_id, "on": on},
        )

    async def mute(
        self,
        organization_id: uuid.UUID,
        member_id: uuid.UUID | None,
        bot_id: uuid.UUID,
        muted: bool,
    ) -> None:
        """No pushes from this agent to this person's devices (or pushes again)."""
        await self._s.execute(
            text(
                "DELETE FROM push_mutes WHERE bot_id = :bot "
                "AND COALESCE(member_id, :nobody) = COALESCE(CAST(:member AS uuid), :nobody)"
            ),
            {"bot": bot_id, "member": member_id, "nobody": NOBODY},
        )
        if muted:
            await self._s.execute(
                text(
                    "INSERT INTO push_mutes (organization_id, member_id, bot_id) "
                    "VALUES (:org, :member, :bot)"
                ),
                {"org": organization_id, "member": member_id, "bot": bot_id},
            )

    async def muted(
        self, organization_id: uuid.UUID, member_id: uuid.UUID | None
    ) -> list[uuid.UUID]:
        """The agents this person muted."""
        rows = await self._s.execute(
            text(
                "SELECT bot_id FROM push_mutes WHERE organization_id = :org "
                "AND COALESCE(member_id, :nobody) = COALESCE(CAST(:member AS uuid), :nobody)"
            ),
            {"org": organization_id, "member": member_id, "nobody": NOBODY},
        )
        return [r.bot_id for r in rows]

    async def waiting(self, organization_id: uuid.UUID, member_id: uuid.UUID | None) -> int:
        """How many of the agents this person sees are waiting on them: the app's badge."""
        return int(
            (
                await self._s.execute(
                    text(
                        "SELECT count(*) FROM bots WHERE organization_id = :org "
                        "AND needs_attention AND deleted_at IS NULL "
                        "AND (CAST(:member AS uuid) IS NULL OR owner_member_id IS NULL "
                        "     OR owner_member_id = :member OR visibility = 'team')"
                    ),
                    {"org": organization_id, "member": member_id},
                )
            ).scalar_one()
        )

    # --- Live Activities -------------------------------------------------------------------

    async def save_live_token(
        self,
        subscription_id: uuid.UUID,
        kind: str,
        token: str,
        *,
        bot_id: uuid.UUID | None = None,
        purpose: str = "",
    ) -> None:
        """A phone's push-to-start token (`start`), or one running activity's (`activity`).
        A phone has one Needs you card, whichever agent it shows: a new one replaces it."""
        await self._s.execute(
            text(
                "DELETE FROM live_activity_tokens WHERE subscription_id = :sub AND kind = :kind "
                "AND purpose = :purpose AND (:purpose = 'needs_you' "
                "OR COALESCE(bot_id, :nobody) = COALESCE(CAST(:bot AS uuid), :nobody))"
            ),
            {
                "sub": subscription_id,
                "kind": kind,
                "bot": bot_id,
                "purpose": purpose,
                "nobody": NOBODY,
            },
        )
        await self._s.execute(
            text(
                "INSERT INTO live_activity_tokens (subscription_id, kind, bot_id, purpose, token) "
                "VALUES (:sub, :kind, :bot, :purpose, :token)"
            ),
            {
                "sub": subscription_id,
                "kind": kind,
                "bot": bot_id,
                "purpose": purpose,
                "token": token,
            },
        )

    async def live_tokens(
        self, subscription_ids: list[uuid.UUID], bot_id: uuid.UUID
    ) -> list[LiveTokenRow]:
        """For these devices: their start tokens, their Needs you card (whichever agent it
        shows), and their activities for this agent."""
        if not subscription_ids:
            return []
        rows = await self._s.execute(
            text(
                "SELECT t.subscription_id, s.endpoint, t.kind, t.bot_id, t.purpose, t.token, "
                "t.updated_at FROM live_activity_tokens t "
                "JOIN push_subscriptions s ON s.id = t.subscription_id "
                "WHERE t.subscription_id = ANY(:subs) AND (t.kind = 'start' "
                "OR t.purpose = 'needs_you' OR t.bot_id = :bot)"
            ),
            {"subs": subscription_ids, "bot": bot_id},
        )
        return [LiveTokenRow(**r._mapping) for r in rows]

    async def finished_activities(self, limit: int = 100) -> list[LiveTokenRow]:
        """Running activities with nothing left to show: a Needs you whose agent no longer
        waits on the person, a Working whose agent's turn is over (or that is gone)."""
        rows = await self._s.execute(
            text(
                """
                SELECT t.subscription_id, s.endpoint, t.kind, t.bot_id, t.purpose, t.token,
                       t.updated_at
                  FROM live_activity_tokens t
                  JOIN push_subscriptions s ON s.id = t.subscription_id
                  LEFT JOIN bots b ON b.id = t.bot_id
                  LEFT JOIN runs r ON r.id = b.last_run_id
                 WHERE t.kind = 'activity'
                   AND (b.id IS NULL OR b.deleted_at IS NOT NULL
                        OR (t.purpose = 'needs_you' AND NOT b.needs_attention)
                        OR (t.purpose = 'working'
                            AND (r.id IS NULL
                                 OR r.status NOT IN ('QUEUED', 'RUNNING', 'WAITING_CHILD')
                                 OR t.updated_at < now() - interval '6 hours')))
                 LIMIT :n
                """
            ),
            {"n": limit},
        )
        return [LiveTokenRow(**r._mapping) for r in rows]

    async def show_on_live(self, row: LiveTokenRow, bot_id: uuid.UUID) -> None:
        """This Needs you card now shows another agent."""
        await self._s.execute(
            text(
                "UPDATE live_activity_tokens SET bot_id = :bot, updated_at = now() "
                "WHERE subscription_id = :sub AND kind = 'activity' AND token = :token"
            ),
            {"bot": bot_id, "sub": row.subscription_id, "token": row.token},
        )

    async def next_need(
        self, subscription_id: uuid.UUID, other_than: uuid.UUID | None
    ) -> NotificationRow | None:
        """The newest need of another agent still waiting on this device's person: what
        their Needs you card shows next."""
        row = (
            await self._s.execute(
                text(
                    """
                    SELECT n.id, n.organization_id, n.bot_id, n.kind, n.title, n.body, n.url,
                           n.created_at, n.member_id, n.promotional
                      FROM push_subscriptions s
                      JOIN bots b ON b.organization_id = s.organization_id
                       AND b.needs_attention AND b.deleted_at IS NULL
                       AND (s.member_id IS NULL OR b.owner_member_id IS NULL
                            OR b.owner_member_id = s.member_id OR b.visibility = 'team')
                      JOIN bot_notifications n ON n.bot_id = b.id
                       AND n.kind IN ('approval', 'sign_in', 'question')
                       AND (n.member_id IS NULL OR n.member_id = s.member_id)
                     WHERE s.id = :sub AND b.id <> COALESCE(CAST(:other AS uuid), :nobody)
                     ORDER BY n.created_at DESC
                     LIMIT 1
                    """
                ),
                {"sub": subscription_id, "other": other_than, "nobody": NOBODY},
            )
        ).first()
        return NotificationRow(**row._mapping) if row is not None else None

    async def drop_live(self, row: LiveTokenRow) -> None:
        await self._s.execute(
            text(
                "DELETE FROM live_activity_tokens WHERE subscription_id = :sub AND kind = :kind "
                "AND token = :token"
            ),
            {"sub": row.subscription_id, "kind": row.kind, "token": row.token},
        )

    async def delivered(self, subscription_id: uuid.UUID, ok: bool) -> None:
        await self._s.execute(
            text(
                "UPDATE push_subscriptions SET "
                "failures = CASE WHEN :ok THEN 0 ELSE failures + 1 END, "
                "last_ok_at = CASE WHEN :ok THEN now() ELSE last_ok_at END WHERE id = :id"
            ),
            {"id": subscription_id, "ok": ok},
        )

    async def drop(self, subscription_id: uuid.UUID) -> None:
        await self._s.execute(
            text("DELETE FROM push_subscriptions WHERE id = :id"), {"id": subscription_id}
        )

    # --- the outbox ------------------------------------------------------------------------

    async def notify(
        self,
        notification_id: uuid.UUID,
        organization_id: uuid.UUID,
        *,
        bot_id: uuid.UUID | None,
        kind: str,
        title: str,
        body: str,
        url: str,
        member_id: uuid.UUID | None = None,
        promotional: bool = False,
    ) -> None:
        """`member_id` is whose devices hear it; None is every device in the organization
        (a runtime without members). A `promotional` note goes only to devices that opted
        in to promotions."""
        await self._s.execute(
            text(
                """
                INSERT INTO bot_notifications (id, organization_id, bot_id, kind, title, body,
                                               url, member_id, promotional)
                VALUES (:id, :org, :bot, :kind, :title, :body, :url, :member, :promo)
                ON CONFLICT (id) DO NOTHING
                """
            ),
            {
                "id": notification_id,
                "org": organization_id,
                "member": member_id,
                "promo": promotional,
                "bot": bot_id,
                "kind": kind,
                "title": title[:120],
                "body": body[:300],
                "url": url[:500],
            },
        )

    async def unsent(self, limit: int = 100) -> list[NotificationRow]:
        rows = (
            await self._s.execute(
                text(
                    "SELECT id, organization_id, bot_id, kind, title, body, url, created_at, "
                    "member_id, promotional FROM bot_notifications WHERE sent_at IS NULL "
                    "ORDER BY created_at LIMIT :n"
                ),
                {"n": limit},
            )
        ).all()
        return [NotificationRow(**r._mapping) for r in rows]

    async def sent(self, notification_id: uuid.UUID) -> bool:
        result = await self._s.execute(
            text("UPDATE bot_notifications SET sent_at = now() WHERE id = :id AND sent_at IS NULL"),
            {"id": notification_id},
        )
        return bool(getattr(result, "rowcount", 0))

    # --- the VAPID key -----------------------------------------------------------------------

    async def key(self) -> PushKeyRow | None:
        row = (
            await self._s.execute(
                text(
                    "SELECT public_key, key_id, nonce, ciphertext FROM push_keys "
                    "WHERE name = 'vapid'"
                )
            )
        ).first()
        if row is None:
            return None
        return PushKeyRow(row.public_key, row.key_id, bytes(row.nonce), bytes(row.ciphertext))

    async def save_key(self, public_key: str, key_id: str, nonce: bytes, ciphertext: bytes) -> bool:
        """False when another process made the key first; read that one instead."""
        result = await self._s.execute(
            text(
                "INSERT INTO push_keys (name, public_key, key_id, nonce, ciphertext) "
                "VALUES ('vapid', :pub, :kid, :nonce, :ct) ON CONFLICT (name) DO NOTHING"
            ),
            {"pub": public_key, "kid": key_id, "nonce": nonce, "ct": ciphertext},
        )
        return bool(getattr(result, "rowcount", 0))
