import {
  NOT_CAPTURED_OFFLINE,
  type InspectionAnswer,
  type InspectionFieldRule,
  type InspectionLineDecision,
  type InspectionOutcome,
  type InspectionResultForOutcome,
  type InspectionResultStatus,
  type LineFacts,
} from "./types";

/**
 * What one answer says, judged against its field.
 *
 * The server makes the same judgement in `app.inspection_field_status`, and the device's
 * verdict is never what gets stored — this copy exists so the storekeeper sees the
 * outcome before posting, with no network. Both are tested from `cases.json`.
 *
 * An answer of the wrong shape is NOT_ANSWERED rather than a guess: "4" typed into a
 * number field, a rating of 2.5, an option nobody defined. Treating any of those as an
 * answer would let a malformed value satisfy a mandatory field, or pass a check it never
 * actually made.
 */
export function inspectionFieldStatus(
  field: InspectionFieldRule,
  value: InspectionAnswer | undefined,
  line: LineFacts,
): InspectionResultStatus {
  if (!field.isVisible) return "NOT_EVALUATED";

  // A bound field reads the line, never the answer — it was never shown as a second input.
  if (field.bindsTo === "PROBE_TEMP") {
    if (line.receiptTempC === null) return "NOT_ANSWERED";
    if (line.itemTempMinC === null || line.itemTempMaxC === null) return "NOT_EVALUATED";
    return line.receiptTempC >= line.itemTempMinC && line.receiptTempC <= line.itemTempMaxC
      ? "PASS"
      : "FAIL";
  }
  if (field.bindsTo !== null) {
    const fact =
      field.bindsTo === "BEST_BEFORE"
        ? line.bestBefore
        : field.bindsTo === "MFG_DATE"
          ? line.mfgDate
          : line.batchNo;
    return isBlank(fact) ? "NOT_ANSWERED" : "NOT_EVALUATED";
  }

  if (value === undefined || value === null) return "NOT_ANSWERED";

  switch (field.fieldType) {
    case "CHECK":
      if (typeof value !== "boolean") return "NOT_ANSWERED";
      return value ? "PASS" : "FAIL";

    case "NUMBER":
      if (!isFiniteNumber(value)) return "NOT_ANSWERED";
      if (field.minValue === null && field.maxValue === null) return "NOT_EVALUATED";
      return withinBounds(value, field.minValue, field.maxValue) ? "PASS" : "FAIL";

    case "RATING":
      if (!isFiniteNumber(value) || !Number.isInteger(value) || value < 1 || value > 5)
        return "NOT_ANSWERED";
      if (field.minValue === null) return "NOT_EVALUATED";
      return value >= field.minValue ? "PASS" : "FAIL";

    case "SINGLE_SELECT": {
      if (typeof value !== "string") return "NOT_ANSWERED";
      const chosen = (field.options ?? []).find((o) => o.value === value);
      if (!chosen) return "NOT_ANSWERED";
      return chosen.passes ? "PASS" : "FAIL";
    }

    case "MULTI_SELECT": {
      if (!Array.isArray(value)) return "NOT_ANSWERED";
      const picked = (value as readonly unknown[]).filter(
        (v): v is string => typeof v === "string",
      );
      const chosen = (field.options ?? []).filter((o) => picked.includes(o.value));
      if (chosen.length === 0) return "NOT_ANSWERED";
      return chosen.every((o) => o.passes) ? "PASS" : "FAIL";
    }

    case "DATE":
    case "TEXT":
      return typeof value === "string" && !isBlank(value) ? "NOT_EVALUATED" : "NOT_ANSWERED";

    case "PHOTO":
      if (value === NOT_CAPTURED_OFFLINE) return "NOT_CAPTURED_OFFLINE";
      return Array.isArray(value) &&
        value.length > 0 &&
        (value as readonly unknown[]).every((v) => typeof v === "string" && !isBlank(v))
        ? "NOT_EVALUATED"
        : "NOT_ANSWERED";

    case "SIGNATURE":
      if (typeof value !== "object" || Array.isArray(value)) return "NOT_ANSWERED";
      if ("personId" in value && !isBlank(value.personId)) return "NOT_EVALUATED";
      if ("noCardReason" in value && !isBlank(value.noCardReason)) return "NOT_EVALUATED";
      return "NOT_ANSWERED";
  }
}

/**
 * Whether this field must be answered before the line can be added.
 *
 * Not on a rejected line (design call C14): turning a wrong or damaged item away on sight
 * needs the floor and a reason, not a fifteen-question form about goods that are going
 * back on the van.
 */
export function inspectionAnswerRequired(
  field: InspectionFieldRule,
  decision: InspectionLineDecision,
): boolean {
  return field.isVisible && field.mandatoryMode === "ALWAYS" && decision !== "REJECT";
}

/**
 * The line's outcome, from the worst failure on it.
 *
 * Only a FAIL counts. A field nobody answered is a missing answer — the mandatory check
 * deals with that — not a failed check, and a photograph the device could not upload is
 * an honest gap, not a fault in the goods.
 */
export function inspectionLineOutcome(
  results: readonly InspectionResultForOutcome[],
): InspectionOutcome {
  const failed = results.filter((r) => r.status === "FAIL");
  if (failed.some((r) => r.blockingMode === "BLOCK")) return "BLOCK";
  if (failed.some((r) => r.blockingMode === "WARN")) return "WARN";
  if (failed.length > 0) return "FAIL_RECORDED";
  if (results.some((r) => r.status === "PASS")) return "PASS";
  return "NOT_EVALUATED";
}

function isBlank(value: string | null): boolean {
  return value === null || value.trim().length === 0;
}

function isFiniteNumber(value: unknown): value is number {
  return typeof value === "number" && Number.isFinite(value);
}

/** Inclusive at both ends: 4.0 °C against a 0–4 range is in range. */
function withinBounds(value: number, min: number | null, max: number | null): boolean {
  return (min === null || value >= min) && (max === null || value <= max);
}
