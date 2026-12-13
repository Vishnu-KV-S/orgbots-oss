"""Leaner turns, held to the measurements that justified them.

**The skill index.** A bot's prompt lists at most `INDEX_IN_PROMPT` skills. That limit
was cut from 40 to 20 on one condition: that ranking (`rank_index`) still puts the skill
a request needs inside it once the library has grown. This holds the condition on the
case it is hardest for — every skill everyone's (no scope to lean on), a library of the
gallery's skills, the marketplace's and 200 unrelated ones that are used more, and
requests worded the way a person asks rather than the way the skill is titled. The
library's stored order, which every bot used before, misses most of them.
"""

from __future__ import annotations

from runtime.domain.skills import INDEX_IN_PROMPT, IndexEntry, rank_index
from runtime.org.catalogue import CATALOGUE
from runtime.org.marketplace import SKILLS

# A person's request, the template of the bot it is put to, and the skill that fits —
# worded to avoid that skill's own name, title and when-to-use.
PARAPHRASES = [
    ("researcher", "What do the experts say about whether four-day weeks work?", "research-brief"),
    ("researcher", "Is this number legit? Someone posted it on LinkedIn", "source-check"),
    ("briefing", "Anything I should know this morning?", "morning-digest"),
    ("inbox", "Anything I need to deal with in my email?", "inbox-triage"),
    ("scheduler", "Am I free on Thursday, and what should I prep for?", "week-ahead"),
    ("developer", "This script crashes when the file is empty", "fix-a-bug"),
    ("developer", "Can you look over my changes in PR 42?", "code-review"),
    ("support", "Someone wrote in asking why their invoice doubled", "support-reply"),
    ("social", "How did people react to our launch tweet?", "mention-sweep"),
    ("seo", "Why aren't we showing up on Google for 'invoice tool'?", "page-audit"),
    ("shopper", "Which robot vacuum should I get for a small flat?", "compare-products"),
    ("travel", "Plan me a long weekend in Kyoto in April", "trip-options"),
    ("meals", "I need easy vegetarian dinners for the week", "weekly-meal-plan"),
    ("executive-assistant", "Who am I seeing at 3 and what do I need to know?", "meeting-brief"),
    ("qa-tester", "Make sure sign-up still works on staging after today's deploy", "e2e-journey"),
    ("on-call", "Pager went off: latency spiking on the API", "alert-triage"),
    ("financial-analyst", "Why did costs jump last month?", "variance-analysis"),
    ("contract-reviewer", "Anything nasty in these terms before I sign?", "contract-summary"),
    ("customer-success", "Is Initech likely to churn?", "account-health"),
    ("grant-writer", "Any funding we could apply for?", "grant-search"),
]

_CHORES = (
    "vendor spreadsheet",
    "office supplies",
    "offsite venue",
    "OKR doc",
    "channel cleanup",
    "onboarding checklist",
    "laptop inventory",
    "expense policy",
    "conference travel",
    "newsletter signups",
    "podcast guests",
    "partner logos",
    "press kit",
    "brand colours",
    "website footer",
    "cookie banner",
    "release calendar",
    "support macros",
    "refund log",
    "invoice reminders",
)


def _library(extra: int = 200) -> list[IndexEntry]:
    """Stored order: the unrelated, more used skills first."""
    entries = [
        IndexEntry(f"chore-{i}", f"Update the {c}", f"Asked to update the {c}.")
        for i, c in enumerate(_CHORES[i % len(_CHORES)] for i in range(extra))
    ]
    names = {e.name for e in entries}
    for m in SKILLS:
        entries.append(IndexEntry(m.name, m.body.title, m.body.when))
        names.add(m.name)
    for entry in CATALOGUE:
        for t in (entry.template, *entry.helpers):
            for s in t.skills:
                if s.name not in names:
                    entries.append(IndexEntry(s.name, s.title, s.when))
                    names.add(s.name)
    return entries


def _role(key: str) -> str:
    t = next(e for e in CATALOGUE if e.key == key).template
    return " ".join((t.label, t.description, t.brief.render()))


def test_the_ranked_index_keeps_the_skill_a_request_needs_within_the_cut() -> None:
    library = _library()
    assert len(library) > 200
    stored = [e.name for e in library[:INDEX_IN_PROMPT]]
    missed_before = [want for _, _, want in PARAPHRASES if want not in stored]
    assert len(missed_before) == len(PARAPHRASES), "the stored order shows none of them"

    worst = 0
    for key, request, want in PARAPHRASES:
        ranked = [e.name for e in rank_index(library, request=request, role=_role(key))]
        position = ranked.index(want) + 1
        assert position <= INDEX_IN_PROMPT, f"{want!r} ranked {position} for {request!r}"
        worst = max(worst, position)
    # Headroom, so a new skill with overlapping words does not tip one over the edge.
    assert worst <= INDEX_IN_PROMPT * 3 // 4, f"worst rank {worst} is close to the cut"
