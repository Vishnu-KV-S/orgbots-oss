"use client";

import {
  ArrowDownTrayIcon,
  ArrowTopRightOnSquareIcon,
  ChevronLeftIcon,
  ChevronRightIcon,
  MagnifyingGlassMinusIcon,
  MagnifyingGlassPlusIcon,
  XMarkIcon,
} from "@/components/icons";
import { useCallback, useEffect, useRef, useState } from "react";
import { createPortal } from "react-dom";
import { cx } from "@/lib/cx";

/**
 * Pictures, looked at properly: over everything, fitted to the window, and zoomable —
 * the wheel or a pinch zooms where the pointer is, a double-click toggles between fit
 * and close-up, a drag pans. A message's (or a step's) pictures are one set to step
 * through with the arrows. Esc, the close button or a click on the backdrop closes it.
 */

export type ViewerImage = {
  src: string;
  name: string;
  /** Shown under the name — a caption, a size. */
  meta?: string;
  /** What a download is saved as, when the name is not a file name (a caption). */
  fileName?: string;
};

const MIN = 1;
const MAX = 8;
const clamp = (v: number, lo: number, hi: number) => Math.min(hi, Math.max(lo, v));

type View = { scale: number; x: number; y: number };
const FIT: View = { scale: 1, x: 0, y: 0 };

export function ImageViewer({
  images,
  start = 0,
  onClose,
}: {
  images: ViewerImage[];
  start?: number;
  onClose: () => void;
}) {
  const [index, setIndex] = useState(clamp(start, 0, images.length - 1));
  const [view, setView] = useState<View>(FIT);
  const [loaded, setLoaded] = useState(false);
  const [failed, setFailed] = useState(false);
  const stage = useRef<HTMLDivElement>(null);
  const pointers = useRef(new Map<number, { x: number; y: number }>());
  const gesture = useRef<{ dist: number; scale: number } | null>(null);
  const dragged = useRef(false);
  const onBackdrop = useRef(false);
  const [moving, setMoving] = useState(false);
  const image = images[index];
  const many = images.length > 1;

  const go = useCallback(
    (step: number) => {
      if (!many) return;
      setIndex((i) => (i + step + images.length) % images.length);
      setView(FIT);
      setLoaded(false);
      setFailed(false);
    },
    [many, images.length],
  );

  /** Zoom by `factor`, keeping the point under (cx, cy) — relative to the stage's
   * centre — where it is. */
  const zoomAt = useCallback((factor: number, cx = 0, cy = 0) => {
    setView((v) => {
      const scale = clamp(v.scale * factor, MIN, MAX);
      if (scale === MIN) return FIT;
      const k = scale / v.scale;
      return { scale, x: cx - (cx - v.x) * k, y: cy - (cy - v.y) * k };
    });
  }, []);

  const centre = (clientX: number, clientY: number) => {
    const r = stage.current?.getBoundingClientRect();
    return r ? [clientX - r.left - r.width / 2, clientY - r.top - r.height / 2] : [0, 0];
  };

  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      if (e.key === "Escape") onClose();
      else if (e.key === "ArrowRight") go(1);
      else if (e.key === "ArrowLeft") go(-1);
      else if (e.key === "+" || e.key === "=") zoomAt(1.5);
      else if (e.key === "-") zoomAt(1 / 1.5);
      else if (e.key === "0") setView(FIT);
      else return;
      e.preventDefault();
    };
    document.addEventListener("keydown", onKey);
    const overflow = document.body.style.overflow;
    document.body.style.overflow = "hidden";
    return () => {
      document.removeEventListener("keydown", onKey);
      document.body.style.overflow = overflow;
    };
  }, [go, onClose, zoomAt]);

  // The wheel is a native listener: React's is passive, and the page must not scroll.
  useEffect(() => {
    const el = stage.current;
    if (!el) return;
    const onWheel = (e: WheelEvent) => {
      e.preventDefault();
      const [x, y] = centre(e.clientX, e.clientY);
      zoomAt(Math.exp(-e.deltaY * (e.ctrlKey ? 0.01 : 0.002)), x, y);
    };
    el.addEventListener("wheel", onWheel, { passive: false });
    return () => el.removeEventListener("wheel", onWheel);
  }, [zoomAt]);

  const onPointerDown = (e: React.PointerEvent) => {
    if ((e.target as HTMLElement).closest("button, a")) return;
    // Capture retargets later events to the stage, so where the press began is noted now.
    onBackdrop.current = e.target === e.currentTarget;
    (e.currentTarget as HTMLElement).setPointerCapture(e.pointerId);
    pointers.current.set(e.pointerId, { x: e.clientX, y: e.clientY });
    dragged.current = false;
    setMoving(true);
    if (pointers.current.size === 2) {
      const [a, b] = [...pointers.current.values()];
      gesture.current = { dist: Math.hypot(a.x - b.x, a.y - b.y), scale: view.scale };
    }
  };

  const onPointerMove = (e: React.PointerEvent) => {
    const prev = pointers.current.get(e.pointerId);
    if (!prev) return;
    const next = { x: e.clientX, y: e.clientY };
    pointers.current.set(e.pointerId, next);
    if (pointers.current.size === 2 && gesture.current) {
      const [a, b] = [...pointers.current.values()];
      const dist = Math.hypot(a.x - b.x, a.y - b.y);
      const [x, y] = centre((a.x + b.x) / 2, (a.y + b.y) / 2);
      const target = clamp((gesture.current.scale * dist) / gesture.current.dist, MIN, MAX);
      zoomAt(target / view.scale, x, y);
      dragged.current = true;
      return;
    }
    const dx = next.x - prev.x;
    const dy = next.y - prev.y;
    if (Math.abs(dx) + Math.abs(dy) > 2) dragged.current = true;
    if (view.scale > 1) setView((v) => ({ ...v, x: v.x + dx, y: v.y + dy }));
  };

  const onPointerUp = (e: React.PointerEvent) => {
    const start = pointers.current.get(e.pointerId);
    pointers.current.delete(e.pointerId);
    if (pointers.current.size < 2) gesture.current = null;
    if (pointers.current.size === 0) setMoving(false);
    // A plain click on the backdrop (not the picture, not a drag) closes.
    if (start && !dragged.current && onBackdrop.current) onClose();
  };

  const onDoubleClick = (e: React.MouseEvent) => {
    if (view.scale > 1) {
      setView(FIT);
      return;
    }
    const [x, y] = centre(e.clientX, e.clientY);
    zoomAt(2.5, x, y);
  };

  if (!image) return null;
  const zoomed = view.scale > 1;

  return createPortal(
    <div className="iv" role="dialog" aria-modal aria-label={image.name}>
      <header className="iv-bar">
        <div className="iv-title">
          <span className="iv-name" title={image.name}>
            {image.name}
          </span>
          <span className="iv-meta">
            {many && `${index + 1} of ${images.length}`}
            {many && image.meta && " · "}
            {image.meta}
          </span>
        </div>
        <div className="iv-tools">
          <button type="button" onClick={() => zoomAt(1 / 1.5)} disabled={!zoomed} title="Zoom out (−)">
            <MagnifyingGlassMinusIcon />
          </button>
          <button
            type="button"
            className="iv-pct"
            onClick={() => setView(FIT)}
            title="Fit to window (0)"
          >
            {Math.round(view.scale * 100)}%
          </button>
          <button
            type="button"
            onClick={() => zoomAt(1.5)}
            disabled={view.scale >= MAX}
            title="Zoom in (+)"
          >
            <MagnifyingGlassPlusIcon />
          </button>
          <span className="iv-sep" />
          <a href={image.src} target="_blank" rel="noreferrer" title="Open original">
            <ArrowTopRightOnSquareIcon />
          </a>
          <a href={image.src} download={image.fileName ?? image.name} title="Download">
            <ArrowDownTrayIcon />
          </a>
          <button type="button" onClick={onClose} title="Close (Esc)" aria-label="Close">
            <XMarkIcon />
          </button>
        </div>
      </header>

      <div
        ref={stage}
        className={cx("iv-stage", zoomed && "zoomed")}
        onPointerDown={onPointerDown}
        onPointerMove={onPointerMove}
        onPointerUp={onPointerUp}
        onPointerCancel={onPointerUp}
        onDoubleClick={onDoubleClick}
      >
        {!loaded && !failed && <span className="spinner iv-spinner" aria-label="Loading" />}
        {failed ? (
          <p className="iv-failed">This picture could not be loaded.</p>
        ) : (
          // eslint-disable-next-line @next/next/no-img-element -- a file from the drive
          <img
            key={image.src}
            src={image.src}
            alt={image.name}
            draggable={false}
            className={cx("iv-img", loaded && "in", moving && "moving")}
            style={{ transform: `translate(${view.x}px, ${view.y}px) scale(${view.scale})` }}
            onLoad={() => setLoaded(true)}
            onError={() => setFailed(true)}
          />
        )}
        {many && (
          <>
            <button type="button" className="iv-nav prev" onClick={() => go(-1)} aria-label="Previous">
              <ChevronLeftIcon />
            </button>
            <button type="button" className="iv-nav next" onClick={() => go(1)} aria-label="Next">
              <ChevronRightIcon />
            </button>
          </>
        )}
      </div>

      {many && (
        <nav className="iv-strip" aria-label="Pictures">
          {images.map((im, i) => (
            <button
              key={im.src}
              type="button"
              className={cx(i === index && "on")}
              onClick={() => go(i - index)}
              aria-label={im.name}
              aria-current={i === index}
            >
              {/* eslint-disable-next-line @next/next/no-img-element -- a thumbnail */}
              <img src={im.src} alt="" loading="lazy" />
            </button>
          ))}
        </nav>
      )}
    </div>,
    document.body,
  );
}
