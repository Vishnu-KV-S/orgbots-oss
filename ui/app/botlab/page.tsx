"use client";

// A visual harness for the robot heads: every preset side by side, no data, no API. Not
// linked from the app. Query: mood, size, only=<index>, still=1 (the resting pose),
// all=1 (every mood in a row), shapes=1 (every head shape), small=1 (the small faces lists use), flat=1 (the CSS
// stand-ins), act=<feeling> (acted out every four seconds), bg=<colour>, gallery=<n> (n cards
// in a scroller, as the template gallery has them; fixed=1 puts them on the fixed stage).
import { useSearchParams } from "next/navigation";
import { Suspense, useEffect, useRef, useState } from "react";
import {
  type Appearance,
  BotFace,
  BotStage,
  FlatFace,
  MOODS,
  PRESETS,
  SHAPES,
  type Mood,
} from "@/features/bots/avatar";
import type { Expression } from "@/features/bots/avatar/head/eyes";

function Lab() {
  const q = useSearchParams();
  const mood = (q.get("mood") ?? "idle") as Mood;
  const size = Number(q.get("size") ?? 240);
  const only = q.get("only");
  const still = Boolean(q.get("still"));
  const feeling = q.get("act");
  const [act, setAct] = useState<{ expr: Expression; n: number } | null>(null);
  useEffect(() => {
    if (!feeling) return;
    let n = 0;
    const play = () => setAct({ expr: feeling as Expression, n: (n += 2) });
    const first = setTimeout(play, 600);
    const timer = setInterval(play, 4000);
    return () => {
      clearTimeout(first);
      clearInterval(timer);
    };
  }, [feeling]);
  const looks = PRESETS.map((p) => p.appearance);
  // Every shape, in the presets' colours by turns.
  const all = q.get("shapes") ? SHAPES.map((sh, i) => ({ ...looks[i % looks.length], shape: sh.id })) : looks;
  const list = only ? [all[Number(only)]] : all;
  const gallery = Number(q.get("gallery") ?? 0);
  if (gallery) return <Gallery looks={all} count={gallery} fixed={Boolean(q.get("fixed"))} />;
  return (
    <BotStage>
      <div style={{ display: "flex", flexWrap: "wrap", gap: 48, padding: 48, background: q.get("bg") ?? "#ffffff" }}>
        {list.map((a, i) => (
          <BotFace key={i} appearance={a} mood={mood} size={size} seed={String(i)} still={still} act={act} />
        ))}
        {q.get("all") &&
          MOODS.map((m, i) => (
            <BotFace key={m.id} appearance={list[i % list.length]} mood={m.id} size={size} seed={m.id} still={still} />
          ))}
        {q.get("small") &&
          [22, 30, 40].flatMap((sz) =>
            list.map((a, i) => (
              <BotFace key={`s${sz}${i}`} appearance={a} mood={mood} size={sz} seed={String(i)} still={still} />
            )),
          )}
        {q.get("flat") &&
          [22, 34, 64].flatMap((sz) => list.map((a, i) => <FlatFace key={`f${sz}${i}`} appearance={a} size={sz} />))}
      </div>
    </BotStage>
  );
}

/** `gallery=<n>`: the template gallery's shape — a scroller of cards with 84 px heads on
 * a stage inside the scroller (`fixed=1`: on the page's fixed stage instead). For
 * profiling scrolling. */
function Gallery({ looks, count, fixed }: { looks: Appearance[]; count: number; fixed: boolean }) {
  const scroller = useRef<HTMLDivElement>(null);
  const cards = (
    <div
      style={{ display: "grid", gridTemplateColumns: "repeat(auto-fill, minmax(190px, 1fr))", gap: 14, padding: 32 }}
    >
      {Array.from({ length: count }, (_, i) => (
        <div key={i} style={{ height: 230, borderRadius: 18, border: "1px solid #ddd", display: "grid", placeItems: "center" }}>
          <BotFace appearance={looks[i % looks.length]} mood="idle" size={84} seed={String(i)} interactive />
        </div>
      ))}
    </div>
  );
  return (
    <BotStage>
      <div id="scroller" ref={scroller} style={{ height: "100vh", overflowY: "auto", display: "flex", flexDirection: "column" }}>
        {fixed ? cards : <BotStage scroller={scroller}>{cards}</BotStage>}
      </div>
    </BotStage>
  );
}

export default function Page() {
  return (
    <Suspense>
      <Lab />
    </Suspense>
  );
}
