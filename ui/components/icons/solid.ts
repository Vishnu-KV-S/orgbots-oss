import * as P from "@phosphor-icons/react/ssr";
import { make } from "./make";

/**
 * The few icons that want weight: a filled star for a favourite, the send and stop
 * buttons, play and pause on a video, and the small bold carets and crosses that sit
 * in tight rows (a disclosure, a chip's remove) where a regular stroke would vanish.
 */
export const ArrowTurnDownRightIcon = make(P.ArrowElbowDownRightIcon, "bold", "ArrowTurnDownRightIcon");
export const ArrowUpIcon = make(P.ArrowUpIcon, "bold", "ArrowUpIcon");
export const ChevronDownIcon = make(P.CaretDownIcon, "bold", "ChevronDownIcon");
export const ChevronRightIcon = make(P.CaretRightIcon, "bold", "ChevronRightIcon");
export const PauseIcon = make(P.PauseIcon, "fill", "PauseIcon");
export const PlayIcon = make(P.PlayIcon, "fill", "PlayIcon");
export const StarIcon = make(P.StarIcon, "fill", "StarIcon");
export const StopIcon = make(P.StopIcon, "fill", "StopIcon");
export const XMarkIcon = make(P.XIcon, "bold", "XMarkIcon");
