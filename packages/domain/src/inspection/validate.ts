import type { InspectionBinding, InspectionFieldDraft, InspectionFieldRule } from "./types";

/**
 * Whether a field has any answer that counts as a failure.
 *
 * A Warn or Block on a field that cannot fail would be a switch that does nothing, which
 * the design lists as a way this feature fails even when it works (call C13). The table
 * constraint `inspection_field_block_needs_a_fail` calls `app.inspection_field_can_fail`,
 * which is this rule in SQL.
 */
export function inspectionFieldCanFail(field: InspectionFieldRule): boolean {
  switch (field.fieldType) {
    case "CHECK":
      return true;
    case "NUMBER":
      return field.bindsTo === "PROBE_TEMP" || field.minValue !== null || field.maxValue !== null;
    case "RATING":
      return field.minValue !== null;
    case "SINGLE_SELECT":
    case "MULTI_SELECT":
      return (field.options ?? []).some((o) => !o.passes);
    default:
      return false;
  }
}

export type InspectionDraftIssueCode =
  | "LABEL_EN_REQUIRED"
  | "OPTIONS_REQUIRED"
  | "OPTIONS_ON_WRONG_TYPE"
  | "OPTION_VALUES_INVALID"
  | "NO_PASSING_OPTION"
  | "RANGE_ON_WRONG_TYPE"
  | "RANGE_INVERTED"
  | "RATING_OUT_OF_SCALE"
  | "CONDITIONAL_NOT_YET"
  | "BINDING_WRONG_TYPE"
  | "BOUND_FIELD_HAS_RANGE"
  | "DUPLICATE_BINDING"
  | "DUPLICATE_SEQUENCE"
  | "BLOCK_ON_UNFAILABLE"
  | "TOO_MANY_VISIBLE_FIELDS";

export interface InspectionDraftIssue {
  code: InspectionDraftIssueCode;
  /** The field it is about, or null when it is about the form as a whole. */
  sequence: number | null;
}

/**
 * PRD section 4 Gate 3a: "a warning in the admin screen when a template exceeds 10
 * visible fields". A warning, never a refusal — the property may need fifteen questions
 * on a meat delivery, and the median completion time is what tells them what that costs.
 */
export const VISIBLE_FIELD_WARNING_THRESHOLD = 10;

/** The input type each binding reads from the receipt line (design call C3). */
const BINDING_FIELD_TYPE: Record<InspectionBinding, InspectionFieldDraft["fieldType"]> = {
  PROBE_TEMP: "NUMBER",
  BEST_BEFORE: "DATE",
  MFG_DATE: "DATE",
  BATCH_NO: "TEXT",
};

/**
 * What is wrong with a draft form before it is saved.
 *
 * The database refuses the same shapes with table constraints, so this is not the
 * control — it is what lets an administrator see every problem at once, in words,
 * instead of meeting them one constraint name at a time.
 */
export function validateInspectionDraft(fields: readonly InspectionFieldDraft[]): {
  errors: InspectionDraftIssue[];
  warnings: InspectionDraftIssue[];
} {
  const errors: InspectionDraftIssue[] = [];
  const seenSequences = new Set<number>();
  const seenBindings = new Set<InspectionBinding>();

  for (const field of fields) {
    const issue = (code: InspectionDraftIssueCode) =>
      errors.push({ code, sequence: field.sequence });

    if (seenSequences.has(field.sequence)) issue("DUPLICATE_SEQUENCE");
    seenSequences.add(field.sequence);

    if (field.label.en.trim().length === 0) issue("LABEL_EN_REQUIRED");

    const isSelect = field.fieldType === "SINGLE_SELECT" || field.fieldType === "MULTI_SELECT";
    if (isSelect) {
      const options = field.options ?? [];
      if (options.length === 0) {
        issue("OPTIONS_REQUIRED");
      } else {
        const values = options.map((o) => o.value.trim());
        if (values.some((v) => v.length === 0) || new Set(values).size !== values.length)
          issue("OPTION_VALUES_INVALID");
        if (!options.some((o) => o.passes)) issue("NO_PASSING_OPTION");
      }
    } else if (field.options !== null) {
      issue("OPTIONS_ON_WRONG_TYPE");
    }

    const bounds = [field.minValue, field.maxValue, field.targetValue];
    const hasRange = bounds.some((b) => b !== null);
    if (hasRange && field.fieldType !== "NUMBER" && field.fieldType !== "RATING") {
      issue("RANGE_ON_WRONG_TYPE");
    } else if (hasRange && field.bindsTo !== null) {
      issue("BOUND_FIELD_HAS_RANGE");
    } else {
      if (field.minValue !== null && field.maxValue !== null && field.minValue > field.maxValue)
        issue("RANGE_INVERTED");
      if (field.fieldType === "RATING" && bounds.some((b) => b !== null && (b < 1 || b > 5)))
        issue("RATING_OUT_OF_SCALE");
    }

    if (field.mandatoryMode === "CONDITIONAL" || field.conditionExpr !== null)
      issue("CONDITIONAL_NOT_YET");

    if (field.bindsTo !== null) {
      if (BINDING_FIELD_TYPE[field.bindsTo] !== field.fieldType) issue("BINDING_WRONG_TYPE");
      if (seenBindings.has(field.bindsTo)) issue("DUPLICATE_BINDING");
      seenBindings.add(field.bindsTo);
    }

    if (field.blockingMode !== "RECORD_ONLY" && !inspectionFieldCanFail(field))
      issue("BLOCK_ON_UNFAILABLE");
  }

  const visible = fields.filter((f) => f.isVisible).length;
  const warnings: InspectionDraftIssue[] =
    visible > VISIBLE_FIELD_WARNING_THRESHOLD
      ? [{ code: "TOO_MANY_VISIBLE_FIELDS", sequence: null }]
      : [];

  return { errors, warnings };
}
