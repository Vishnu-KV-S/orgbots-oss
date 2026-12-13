import type { Icon } from "@phosphor-icons/react";
import * as P from "@phosphor-icons/react/ssr";
import { make } from "./make";

/**
 * The app's icons, by meaning: Phosphor's line icons at their light weight, the same
 * glyphs the iOS app draws (`mobile/ios-native/Orgbots/Design/Icons.swift`), so a
 * meaning has one picture on every screen. (`./solid` has the filled and bold ones,
 * for the few places that want weight.)
 *
 * The SSR build of each glyph is used everywhere: it needs no React context, so the
 * same icon renders in a server component and a client one.
 */
const WEIGHT = "light" as const;
const i = (glyph: Icon, name: string) => make(glyph, WEIGHT, name);
/** A bare stroke — a plus, a cross, a caret, an arrow: the same light line. */
const line = (glyph: Icon, name: string) => make(glyph, WEIGHT, name);

export type { IconProps } from "./make";

/** An agent: a head with a circuit in it, as the phone draws one. */
export const AgentIcon = i(P.HeadCircuitIcon, "AgentIcon");
/** A chat with an agent. */
export const ChatIcon = i(P.ChatCircleIcon, "ChatIcon");
/** A project: its board. */
export const ProjectIcon = i(P.KanbanIcon, "ProjectIcon");
export const GaugeIcon = i(P.GaugeIcon, "GaugeIcon");
/** The organization drawn as a map of wires. */
export const MapIcon = i(P.TreeStructureIcon, "MapIcon");
export const AcademicCapIcon = i(P.GraduationCapIcon, "AcademicCapIcon");
export const AlignCenterIcon = line(P.TextAlignCenterIcon, "AlignCenterIcon");
export const AlignLeftIcon = line(P.TextAlignLeftIcon, "AlignLeftIcon");
export const AlignRightIcon = line(P.TextAlignRightIcon, "AlignRightIcon");
export const ArrowDownIcon = line(P.ArrowDownIcon, "ArrowDownIcon");
export const ArrowDownTrayIcon = i(P.DownloadSimpleIcon, "ArrowDownTrayIcon");
export const ArrowLeftIcon = line(P.ArrowLeftIcon, "ArrowLeftIcon");
export const ArrowPathIcon = line(P.ArrowsClockwiseIcon, "ArrowPathIcon");
export const ArrowRightIcon = line(P.ArrowRightIcon, "ArrowRightIcon");
export const ArrowsPointingInIcon = line(P.ArrowsInSimpleIcon, "ArrowsPointingInIcon");
export const ArrowsPointingOutIcon = line(P.ArrowsOutSimpleIcon, "ArrowsPointingOutIcon");
export const ArrowsRightLeftIcon = line(P.ArrowsLeftRightIcon, "ArrowsRightLeftIcon");
export const ArrowsUpDownIcon = line(P.ArrowsDownUpIcon, "ArrowsUpDownIcon");
export const ArrowTopRightOnSquareIcon = i(P.ArrowSquareOutIcon, "ArrowTopRightOnSquareIcon");
export const ArrowTurnDownLeftIcon = line(P.ArrowElbowDownLeftIcon, "ArrowTurnDownLeftIcon");
export const ArrowUpTrayIcon = i(P.UploadSimpleIcon, "ArrowUpTrayIcon");
export const ArrowUturnLeftIcon = line(P.ArrowUUpLeftIcon, "ArrowUturnLeftIcon");
export const BarsArrowDownIcon = i(P.SortDescendingIcon, "BarsArrowDownIcon");
export const BarsArrowUpIcon = i(P.SortAscendingIcon, "BarsArrowUpIcon");
export const BeakerIcon = i(P.FlaskIcon, "BeakerIcon");
export const BoldIcon = line(P.TextBIcon, "BoldIcon");
export const BoltIcon = i(P.LightningIcon, "BoltIcon");
export const BookmarkIcon = i(P.BookmarkSimpleIcon, "BookmarkIcon");
export const BookmarkSlashIcon = i(P.EraserIcon, "BookmarkSlashIcon");
export const BookOpenIcon = i(P.BookOpenTextIcon, "BookOpenIcon");
export const BuildingOffice2Icon = i(P.BuildingsIcon, "BuildingOffice2Icon");
export const CalculatorIcon = i(P.CalculatorIcon, "CalculatorIcon");
export const CalendarCheckIcon = i(P.CalendarCheckIcon, "CalendarCheckIcon");
export const CalendarIcon = i(P.CalendarBlankIcon, "CalendarIcon");
export const CalendarPlusIcon = i(P.CalendarPlusIcon, "CalendarPlusIcon");
export const CalendarXIcon = i(P.CalendarXIcon, "CalendarXIcon");
export const ChatBubbleLeftEllipsisIcon = i(P.ChatCircleDotsIcon, "ChatBubbleLeftEllipsisIcon");
export const ChatBubbleLeftRightIcon = i(P.ChatsCircleIcon, "ChatBubbleLeftRightIcon");
export const ChatReadIcon = i(P.ChatCenteredTextIcon, "ChatReadIcon");
export const CheckIcon = line(P.CheckIcon, "CheckIcon");
export const ChevronDownIcon = line(P.CaretDownIcon, "ChevronDownIcon");
export const ChevronLeftIcon = line(P.CaretLeftIcon, "ChevronLeftIcon");
export const ChevronRightIcon = line(P.CaretRightIcon, "ChevronRightIcon");
export const ChevronUpDownIcon = line(P.CaretUpDownIcon, "ChevronUpDownIcon");
export const ChevronUpIcon = line(P.CaretUpIcon, "ChevronUpIcon");
export const ClipboardDocumentCheckIcon = i(P.ClipboardTextIcon, "ClipboardDocumentCheckIcon");
export const ClipboardDocumentListIcon = i(P.ListChecksIcon, "ClipboardDocumentListIcon");
export const ClipboardIcon = i(P.ClipboardIcon, "ClipboardIcon");
export const ClockIcon = i(P.ClockIcon, "ClockIcon");
export const Cog6ToothIcon = i(P.GearSixIcon, "Cog6ToothIcon");
export const CommandLineIcon = i(P.TerminalWindowIcon, "CommandLineIcon");
export const ComputerDesktopIcon = i(P.MonitorIcon, "ComputerDesktopIcon");
export const CursorArrowRaysIcon = i(P.CursorClickIcon, "CursorArrowRaysIcon");
export const CursorArrowRippleIcon = i(P.CursorIcon, "CursorArrowRippleIcon");
export const DocumentArrowDownIcon = i(P.FileArrowDownIcon, "DocumentArrowDownIcon");
export const DocumentDuplicateIcon = i(P.CopyIcon, "DocumentDuplicateIcon");
export const DocumentIcon = i(P.FileIcon, "DocumentIcon");
export const DocumentPlusIcon = i(P.FilePlusIcon, "DocumentPlusIcon");
export const DocumentTextIcon = i(P.FileTextIcon, "DocumentTextIcon");
export const EllipsisHorizontalIcon = line(P.DotsThreeIcon, "EllipsisHorizontalIcon");
export const EyeIcon = i(P.EyeIcon, "EyeIcon");
export const FilmIcon = i(P.FilmStripIcon, "FilmIcon");
export const FolderArrowDownIcon = i(P.ArrowSquareInIcon, "FolderArrowDownIcon");
export const FolderIcon = i(P.FolderSimpleIcon, "FolderIcon");
export const FolderMinusIcon = i(P.FolderMinusIcon, "FolderMinusIcon");
export const FolderOpenIcon = i(P.FolderOpenIcon, "FolderOpenIcon");
export const FolderPlusIcon = i(P.FolderPlusIcon, "FolderPlusIcon");
export const FolderUserIcon = i(P.FolderUserIcon, "FolderUserIcon");
export const GlobeAltIcon = i(P.GlobeSimpleIcon, "GlobeAltIcon");
export const HandThumbDownIcon = i(P.ThumbsDownIcon, "HandThumbDownIcon");
export const HandThumbUpIcon = i(P.ThumbsUpIcon, "HandThumbUpIcon");
export const IdBadgeIcon = i(P.IdentificationBadgeIcon, "IdBadgeIcon");
export const InformationCircleIcon = i(P.InfoIcon, "InformationCircleIcon");
export const ItalicIcon = line(P.TextItalicIcon, "ItalicIcon");
export const KeyIcon = i(P.KeyIcon, "KeyIcon");
export const LinkIcon = i(P.LinkSimpleIcon, "LinkIcon");
export const ListBulletIcon = i(P.ListBulletsIcon, "ListBulletIcon");
export const ListChecksIcon = i(P.ListChecksIcon, "ListChecksIcon");
export const ListPlusIcon = i(P.ListPlusIcon, "ListPlusIcon");
export const LockClosedIcon = i(P.LockSimpleIcon, "LockClosedIcon");
export const MagnifyingGlassIcon = i(P.MagnifyingGlassIcon, "MagnifyingGlassIcon");
export const MagnifyingGlassMinusIcon = i(P.MagnifyingGlassMinusIcon, "MagnifyingGlassMinusIcon");
export const MagnifyingGlassPlusIcon = i(P.MagnifyingGlassPlusIcon, "MagnifyingGlassPlusIcon");
export const MicrophoneIcon = i(P.MicrophoneIcon, "MicrophoneIcon");
export const MusicalNoteIcon = i(P.MusicNoteIcon, "MusicalNoteIcon");
export const NoSymbolIcon = i(P.ProhibitIcon, "NoSymbolIcon");
export const PaintBucketIcon = i(P.PaintBucketIcon, "PaintBucketIcon");
export const PaperClipIcon = i(P.PaperclipIcon, "PaperClipIcon");
export const PaperPlaneIcon = i(P.PaperPlaneTiltIcon, "PaperPlaneIcon");
export const MegaphoneIcon = i(P.MegaphoneIcon, "MegaphoneIcon");
export const PauseCircleIcon = i(P.PauseCircleIcon, "PauseCircleIcon");
export const PencilIcon = i(P.PencilSimpleIcon, "PencilIcon");
export const PencilSquareIcon = i(P.NotePencilIcon, "PencilSquareIcon");
export const PhotoIcon = i(P.ImageIcon, "PhotoIcon");
export const PlayIcon = i(P.PlayIcon, "PlayIcon");
export const PlusIcon = line(P.PlusIcon, "PlusIcon");
export const ShieldCheckIcon = i(P.ShieldCheckIcon, "ShieldCheckIcon");
export const SnowflakeIcon = i(P.SnowflakeIcon, "SnowflakeIcon");
export const SkillsIcon = i(P.PuzzlePieceIcon, "SkillsIcon");
export const SpeakerWaveIcon = i(P.SpeakerHighIcon, "SpeakerWaveIcon");
export const Square2StackIcon = i(P.CopySimpleIcon, "Square2StackIcon");
export const Squares2X2Icon = i(P.SquaresFourIcon, "Squares2X2Icon");
export const StopCircleIcon = i(P.StopCircleIcon, "StopCircleIcon");
export const TableCellsIcon = i(P.TableIcon, "TableCellsIcon");
export const TableEditIcon = i(P.NotePencilIcon, "TableEditIcon");
export const TableRowsIcon = i(P.RowsIcon, "TableRowsIcon");
export const TargetIcon = i(P.TargetIcon, "TargetIcon");
export const TextColorIcon = i(P.TextAUnderlineIcon, "TextColorIcon");
export const TrashIcon = i(P.TrashIcon, "TrashIcon");
export const UserGroupIcon = i(P.UsersIcon, "UserGroupIcon");
export const UserMinusIcon = i(P.UserMinusIcon, "UserMinusIcon");
export const UserPlusIcon = i(P.UserPlusIcon, "UserPlusIcon");
export const ViewfinderCircleIcon = i(P.ScanIcon, "ViewfinderCircleIcon");
export const WaveformIcon = i(P.WaveformIcon, "WaveformIcon");
export const XMarkIcon = line(P.XIcon, "XMarkIcon");
