"use client";

import { ArrowDownTrayIcon, FilmIcon } from "@/components/icons";
import { PauseIcon, PlayIcon } from "@/components/icons/solid";
import { type CSSProperties, useEffect, useRef, useState } from "react";
import { cx } from "@/lib/cx";

/**
 * Video and audio from the team drive, played where they are shown — in the chat and
 * in the Files pane. The bytes come from the drive's `/raw`, which answers the byte
 * ranges a player asks for as it plays and seeks (a few megabytes at a time, so a big
 * video starts at once) and tags them so what was fetched is not fetched again.
 *
 * A video keeps the browser's own controls — full screen, picture in picture, the
 * keyboard — and audio gets a quiet player in the app's own look. Only one thing plays
 * at a time: starting one pauses the rest.
 */

export type MediaKind = "video" | "audio";

/** Whether a file plays, by its kind or (for a file stored before kinds named media)
 * its media type. */
export function mediaOf(file: { kind: string; media_type?: string }): MediaKind | null {
  if (file.kind === "video" || file.media_type?.startsWith("video/")) return "video";
  if (file.kind === "audio" || file.media_type?.startsWith("audio/")) return "audio";
  return null;
}

// One at a time: a capturing listener, installed once, pauses every other player.
if (typeof document !== "undefined") {
  document.addEventListener(
    "play",
    (e) => {
      for (const el of document.querySelectorAll<HTMLMediaElement>("video, audio")) {
        if (el !== e.target && !el.paused) el.pause();
      }
    },
    true,
  );
}

function clock(s: number): string {
  if (!Number.isFinite(s) || s < 0) return "0:00";
  const h = Math.floor(s / 3600);
  const m = Math.floor((s % 3600) / 60);
  const sec = Math.floor(s % 60)
    .toString()
    .padStart(2, "0");
  return h ? `${h}:${m.toString().padStart(2, "0")}:${sec}` : `${m}:${sec}`;
}

function DownloadLink({ src, name }: { src: string; name: string }) {
  return (
    <a className="cb-btn" href={src} download={name} title={`Download ${name}`}>
      <ArrowDownTrayIcon />
      <span className="cb-btn-label">Download</span>
    </a>
  );
}

const CANT_PLAY = "This browser can’t play it — download it instead.";
const SPEEDS = [1, 1.25, 1.5, 2, 0.75];

function AudioPlayer({ src, name, meta }: { src: string; name: string; meta?: string }) {
  const el = useRef<HTMLAudioElement>(null);
  const [playing, setPlaying] = useState(false);
  const [waiting, setWaiting] = useState(false);
  const [time, setTime] = useState(0);
  const [duration, setDuration] = useState(0);
  const [buffered, setBuffered] = useState(0);
  const [speed, setSpeed] = useState(1);
  const [failed, setFailed] = useState(false);

  useEffect(() => {
    const a = el.current;
    if (!a) return;
    const sync = () => {
      setTime(a.currentTime);
      setDuration(Number.isFinite(a.duration) ? a.duration : 0);
      const b = a.buffered;
      setBuffered(b.length ? b.end(b.length - 1) : 0);
    };
    const on: Record<string, () => void> = {
      play: () => setPlaying(true),
      pause: () => setPlaying(false),
      ended: () => setPlaying(false),
      waiting: () => setWaiting(true),
      playing: () => setWaiting(false),
      canplay: () => setWaiting(false),
      timeupdate: sync,
      progress: sync,
      loadedmetadata: sync,
      durationchange: sync,
      error: () => setFailed(true),
    };
    for (const [k, f] of Object.entries(on)) a.addEventListener(k, f);
    return () => {
      for (const [k, f] of Object.entries(on)) a.removeEventListener(k, f);
    };
  }, []);

  const toggle = () => {
    const a = el.current;
    if (!a) return;
    if (a.paused) void a.play().catch(() => setFailed(true));
    else a.pause();
  };

  const pct = (v: number) => (duration ? `${Math.min(100, (v / duration) * 100)}%` : "0%");

  return (
    <figure className="media audio">
      <audio ref={el} src={src} preload="metadata" />
      <div className="media-row">
        <button
          type="button"
          className={cx("media-play", waiting && playing && "waiting")}
          onClick={toggle}
          disabled={failed}
          aria-label={playing ? "Pause" : "Play"}
        >
          {playing ? <PauseIcon /> : <PlayIcon />}
        </button>
        <div className="media-text">
          <span className="media-name" title={name}>
            {name}
          </span>
          {failed ? (
            <span className="media-meta">{CANT_PLAY}</span>
          ) : (
            <div className="media-track">
              <div
                className="media-scrub"
                style={{ "--played": pct(time), "--loaded": pct(buffered) } as CSSProperties}
              >
                <input
                  type="range"
                  min={0}
                  max={duration || 0}
                  step={0.1}
                  value={time}
                  disabled={!duration}
                  aria-label="Seek"
                  onChange={(e) => {
                    const t = Number(e.target.value);
                    if (el.current) el.current.currentTime = t;
                    setTime(t);
                  }}
                />
              </div>
              <span className="media-time">
                {clock(time)} / {duration ? clock(duration) : (meta ?? "–:––")}
              </span>
            </div>
          )}
        </div>
        {!failed && (
          <button
            type="button"
            className="cb-btn media-speed"
            title="Playback speed"
            onClick={() => {
              const next = SPEEDS[(SPEEDS.indexOf(speed) + 1) % SPEEDS.length];
              setSpeed(next);
              if (el.current) el.current.playbackRate = next;
            }}
          >
            {speed}×
          </button>
        )}
        <DownloadLink src={src} name={name} />
      </div>
    </figure>
  );
}

function VideoPlayer({ src, name, meta }: { src: string; name: string; meta?: string }) {
  const [failed, setFailed] = useState(false);
  const [portrait, setPortrait] = useState(false);
  if (failed) {
    return (
      <figure className="media audio">
        <div className="media-row">
          <span className="media-icon">
            <FilmIcon />
          </span>
          <span className="media-text">
            <span className="media-name" title={name}>
              {name}
            </span>
            <span className="media-meta">{CANT_PLAY}</span>
          </span>
          <DownloadLink src={src} name={name} />
        </div>
      </figure>
    );
  }
  return (
    <figure className={cx("media video", portrait && "portrait")}>
      <div className="media-frame">
        {/* `#t=0.001` makes Safari draw the first frame instead of a black box. */}
        <video
          src={`${src}#t=0.001`}
          controls
          playsInline
          preload="metadata"
          onLoadedMetadata={(e) =>
            setPortrait(e.currentTarget.videoHeight > e.currentTarget.videoWidth)
          }
          onError={() => setFailed(true)}
        />
      </div>
      <figcaption>
        <span className="media-name" title={name}>
          {name}
        </span>
        {meta && <span className="media-meta">{meta}</span>}
        <DownloadLink src={src} name={name} />
      </figcaption>
    </figure>
  );
}

export function MediaPlayer({
  kind,
  src,
  name,
  meta,
}: {
  kind: MediaKind;
  src: string;
  name: string;
  /** A line under the name: type and size. */
  meta?: string;
}) {
  return kind === "video" ? (
    <VideoPlayer src={src} name={name} meta={meta} />
  ) : (
    <AudioPlayer src={src} name={name} meta={meta} />
  );
}
