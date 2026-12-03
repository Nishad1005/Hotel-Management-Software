import type { EnforcementMode } from "../perishables/enforcement-mode";

/**
 * The configurable inspection form at Terminal 1 — PRD section 4, Gate 3a.
 *
 * Every string here is also a Postgres enum value (`public.inspection_*`). They are the
 * same strings on purpose: the rules run on the device and again on the server, and a
 * value spelled two ways is a field that silently never matches. The design is
 * docs/superpowers/specs/2026-12-03-inspection-templates-design.md.
 */

export const INSPECTION_FIELD_TYPES = [
  "CHECK",
  "NUMBER",
  "DATE",
  "TEXT",
  "SINGLE_SELECT",
  "MULTI_SELECT",
  "PHOTO",
  "RATING",
  "SIGNATURE",
] as const;
export type InspectionFieldType = (typeof INSPECTION_FIELD_TYPES)[number];

/** CONDITIONAL exists so the data model is right; publishing it is refused until P2. */
export const INSPECTION_MANDATORY_MODES = ["ALWAYS", "CONDITIONAL", "NEVER"] as const;
export type InspectionMandatoryMode = (typeof INSPECTION_MANDATORY_MODES)[number];

/**
 * A value the receipt line already captures, which a field can point at instead of
 * asking for it a second time (design call C3). Asking twice is the thing PRD section 2
 * principle 3 says gets fabricated within a fortnight.
 */
export const INSPECTION_BINDINGS = ["PROBE_TEMP", "BEST_BEFORE", "MFG_DATE", "BATCH_NO"] as const;
export type InspectionBinding = (typeof INSPECTION_BINDINGS)[number];

/** Vendor tier joins at P3, when the party carries a tier. */
export const INSPECTION_SCOPES = ["GLOBAL", "CATEGORY", "ITEM"] as const;
export type InspectionScope = (typeof INSPECTION_SCOPES)[number];

export const INSPECTION_RESULT_STATUSES = [
  "PASS",
  "FAIL",
  "NOT_EVALUATED",
  "NOT_ANSWERED",
  "NOT_CAPTURED_OFFLINE",
] as const;
export type InspectionResultStatus = (typeof INSPECTION_RESULT_STATUSES)[number];

/**
 * FAIL_RECORDED is not PASS. A record-only check that failed is still a failure the
 * register has to show; reporting it as a pass would be a false statement on an FSSAI
 * record.
 */
export const INSPECTION_OUTCOMES = [
  "PASS",
  "FAIL_RECORDED",
  "WARN",
  "BLOCK",
  "NOT_EVALUATED",
] as const;
export type InspectionOutcome = (typeof INSPECTION_OUTCOMES)[number];

/** Gate 4's three decisions, per line (PRD section 4). */
export type InspectionLineDecision = "ACCEPT" | "ACCEPT_PARTIAL" | "REJECT";

/** The answer a PHOTO field carries when the device could not upload (design call C10). */
export const NOT_CAPTURED_OFFLINE = "NOT_CAPTURED_OFFLINE";

/** English is required; Assamese and Hindi are entered per field where the property has them. */
export interface LocalizedLabel {
  en: string;
  as?: string;
  hi?: string;
}

export interface SelectOption {
  value: string;
  label: LocalizedLabel;
  /** Whether choosing this option counts as a pass. "Grade C" is a real answer that fails. */
  passes: boolean;
}

/** What the rules need to know about a field — no more, so both implementations share it. */
export interface InspectionFieldRule {
  fieldType: InspectionFieldType;
  isVisible: boolean;
  mandatoryMode: InspectionMandatoryMode;
  blockingMode: EnforcementMode;
  minValue: number | null;
  maxValue: number | null;
  options: readonly SelectOption[] | null;
  bindsTo: InspectionBinding | null;
}

/** A field as an administrator edits it. */
export interface InspectionFieldDraft extends InspectionFieldRule {
  sequence: number;
  label: LocalizedLabel;
  help: string | null;
  /** Shown to the storekeeper as the value to aim for. Never decides a pass. */
  targetValue: number | null;
  /** P2. Always null until conditional logic ships. */
  conditionExpr: string | null;
}

/** What the receipt line itself already holds, which bound fields read instead of asking. */
export interface LineFacts {
  receiptTempC: number | null;
  /** The item's own range. A bound temperature field never carries a range of its own. */
  itemTempMinC: number | null;
  itemTempMaxC: number | null;
  bestBefore: string | null;
  mfgDate: string | null;
  batchNo: string | null;
}

/**
 * One answer. CHECK is a boolean; NUMBER and RATING are numbers; DATE (YYYY-MM-DD), TEXT
 * and SINGLE_SELECT are strings; MULTI_SELECT is the chosen values; PHOTO is the content
 * addresses taken, or `NOT_CAPTURED_OFFLINE`; SIGNATURE is a scanned card or the reason
 * there was none (design call C6).
 */
export type InspectionAnswer =
  | boolean
  | number
  | string
  | readonly string[]
  | { personId: string }
  | { noCardReason: string }
  | null;

export interface InspectionResultForOutcome {
  status: InspectionResultStatus;
  blockingMode: EnforcementMode;
}
