/**
 * The primitives the platform admin panel (`features/platform`) and a reseller's panel
 * (`features/reseller`) are both built from. Styles: `styles/panel.css`.
 */

export { PanelShell, PageHead, Panel, PanelState, Banner, type NavItem } from "./PanelShell";
export {
  Btn,
  CopyButton,
  Hint,
  Mono,
  Notice,
  Segmented,
  StatGrid,
  StatTile,
  Tag,
  copyToClipboard,
  statusTone,
  type TagTone,
} from "./controls";
export { Cell, DataTable, type Column } from "./DataTable";
export { ConfirmDialog, Drawer } from "./overlays";
export {
  FormActions,
  FormGrid,
  FormRow,
  FormSection,
  MoneyInput,
  SearchBox,
  Select,
  TextArea,
  TextInput,
  Toggle,
} from "./form";
export {
  AI_CURRENCY,
  AssignPlanForm,
  DetailBlock,
  ModelUsageTable,
  OrgDetailBody,
  PaymentsTable,
  RevenueTable,
  SignupsChart,
  UsageMeters,
  orgColumns,
} from "./records";
export {
  PlanBasicsFields,
  PlanCard,
  draftToInput,
  limitsSummary,
  planToDraft,
  type PlanDraft,
} from "./plans";
export { useDebounced, useFlash, useTab } from "./hooks";
export * from "./format";
export * from "./icons";
export { BrandFields, LogoPreview, isAccent } from "./brand";
