import { describe, expect, test } from "vitest";
import cases from "./cases.json";
import {
  inspectionAnswerRequired,
  inspectionFieldStatus,
  inspectionLineOutcome,
  type InspectionAnswer,
  type InspectionFieldRule,
  type InspectionLineDecision,
  type InspectionOutcome,
  type InspectionResultForOutcome,
  type InspectionResultStatus,
  type LineFacts,
} from "./index";

/**
 * The shared cases.
 *
 * These rules exist twice — here, so a storekeeper sees the outcome before posting with
 * no network, and in SQL, because the server is the one that has to be right. Two
 * implementations of one rule drift (CLAUDE.md 16), so both are tested from this one
 * file: `scripts/gen-inspection-cases.mjs` turns it into pgTAP, and CI fails if that
 * generated file is stale. A case added here is a case added to both.
 */

const fieldDefaults = cases.fieldDefaults as InspectionFieldRule;
const lineDefaults = cases.lineDefaults as LineFacts;

describe("inspectionFieldStatus", () => {
  for (const c of cases.status) {
    test(c.name, () => {
      const field = { ...fieldDefaults, ...c.field } as InspectionFieldRule;
      const line = { ...lineDefaults, ...("line" in c ? c.line : {}) } as LineFacts;
      expect(inspectionFieldStatus(field, c.value as InspectionAnswer, line)).toBe(
        c.expected as InspectionResultStatus,
      );
    });
  }

  // JSON cannot carry NaN, and neither can jsonb, so this one lives only on this side.
  test("number that is NaN is not an answer", () => {
    const field = { ...fieldDefaults, fieldType: "NUMBER", minValue: 0, maxValue: 4 } as const;
    expect(inspectionFieldStatus(field, Number.NaN, lineDefaults)).toBe("NOT_ANSWERED");
  });

  test("a value that never arrived is not an answer", () => {
    expect(inspectionFieldStatus(fieldDefaults, undefined, lineDefaults)).toBe("NOT_ANSWERED");
  });
});

describe("inspectionAnswerRequired", () => {
  for (const c of cases.required) {
    test(c.name, () => {
      const field = { ...fieldDefaults, ...c.field } as InspectionFieldRule;
      expect(inspectionAnswerRequired(field, c.decision as InspectionLineDecision)).toBe(
        c.expected,
      );
    });
  }
});

describe("inspectionLineOutcome", () => {
  for (const c of cases.outcome) {
    test(c.name, () => {
      expect(inspectionLineOutcome(c.results as InspectionResultForOutcome[])).toBe(
        c.expected as InspectionOutcome,
      );
    });
  }
});
