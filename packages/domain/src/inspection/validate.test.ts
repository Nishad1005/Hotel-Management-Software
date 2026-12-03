import { describe, expect, test } from "vitest";
import {
  inspectionFieldCanFail,
  validateInspectionDraft,
  type InspectionFieldDraft,
  type SelectOption,
} from "./index";

const check: InspectionFieldDraft = {
  sequence: 1,
  fieldType: "CHECK",
  label: { en: "Packaging intact" },
  help: null,
  isVisible: true,
  mandatoryMode: "NEVER",
  blockingMode: "RECORD_ONLY",
  minValue: null,
  maxValue: null,
  targetValue: null,
  options: null,
  bindsTo: null,
  conditionExpr: null,
};

const grades: SelectOption[] = [
  { value: "A", label: { en: "Grade A" }, passes: true },
  { value: "C", label: { en: "Grade C" }, passes: false },
];

/** One field changed from a valid CHECK, at sequence 1. */
function field(change: Partial<InspectionFieldDraft>): InspectionFieldDraft {
  return { ...check, ...change };
}

function errorsOf(...fields: InspectionFieldDraft[]) {
  return validateInspectionDraft(fields).errors;
}

describe("validateInspectionDraft", () => {
  test("a valid two-field draft has no errors and no warnings", () => {
    const temp = field({
      sequence: 2,
      fieldType: "NUMBER",
      label: { en: "Core temperature", as: "ভিতৰৰ উষ্ণতা" },
      minValue: 0,
      maxValue: 4,
      blockingMode: "WARN",
    });
    expect(validateInspectionDraft([check, temp])).toEqual({ errors: [], warnings: [] });
  });

  test("LABEL_EN_REQUIRED", () => {
    expect(errorsOf(field({ label: { en: "   ", hi: "पैकिंग" } }))).toEqual([
      { code: "LABEL_EN_REQUIRED", sequence: 1 },
    ]);
  });

  test("OPTIONS_REQUIRED", () => {
    expect(errorsOf(field({ fieldType: "SINGLE_SELECT", options: [] }))).toEqual([
      { code: "OPTIONS_REQUIRED", sequence: 1 },
    ]);
  });

  test("OPTIONS_ON_WRONG_TYPE", () => {
    expect(errorsOf(field({ options: grades }))).toEqual([
      { code: "OPTIONS_ON_WRONG_TYPE", sequence: 1 },
    ]);
  });

  test("OPTION_VALUES_INVALID — a value used twice", () => {
    const twice = [...grades, { value: "A", label: { en: "Also A" }, passes: true }];
    expect(errorsOf(field({ fieldType: "SINGLE_SELECT", options: twice }))).toEqual([
      { code: "OPTION_VALUES_INVALID", sequence: 1 },
    ]);
  });

  test("OPTION_VALUES_INVALID — a blank value", () => {
    const blank = [...grades, { value: " ", label: { en: "Unknown" }, passes: true }];
    expect(errorsOf(field({ fieldType: "MULTI_SELECT", options: blank }))).toEqual([
      { code: "OPTION_VALUES_INVALID", sequence: 1 },
    ]);
  });

  test("NO_PASSING_OPTION", () => {
    const allFail = grades.map((o) => ({ ...o, passes: false }));
    expect(errorsOf(field({ fieldType: "SINGLE_SELECT", options: allFail }))).toEqual([
      { code: "NO_PASSING_OPTION", sequence: 1 },
    ]);
  });

  test("RANGE_ON_WRONG_TYPE", () => {
    expect(errorsOf(field({ fieldType: "TEXT", targetValue: 3 }))).toEqual([
      { code: "RANGE_ON_WRONG_TYPE", sequence: 1 },
    ]);
  });

  test("RANGE_INVERTED", () => {
    expect(errorsOf(field({ fieldType: "NUMBER", minValue: 5, maxValue: 1 }))).toEqual([
      { code: "RANGE_INVERTED", sequence: 1 },
    ]);
  });

  test("RATING_OUT_OF_SCALE", () => {
    expect(errorsOf(field({ fieldType: "RATING", minValue: 0 }))).toEqual([
      { code: "RATING_OUT_OF_SCALE", sequence: 1 },
    ]);
  });

  test("CONDITIONAL_NOT_YET — the mode", () => {
    expect(errorsOf(field({ mandatoryMode: "CONDITIONAL" }))).toEqual([
      { code: "CONDITIONAL_NOT_YET", sequence: 1 },
    ]);
  });

  test("CONDITIONAL_NOT_YET — an expression", () => {
    expect(errorsOf(field({ conditionExpr: "temperature > 4" }))).toEqual([
      { code: "CONDITIONAL_NOT_YET", sequence: 1 },
    ]);
  });

  test("BINDING_WRONG_TYPE", () => {
    expect(errorsOf(field({ fieldType: "TEXT", bindsTo: "PROBE_TEMP" }))).toEqual([
      { code: "BINDING_WRONG_TYPE", sequence: 1 },
    ]);
  });

  test("BOUND_FIELD_HAS_RANGE", () => {
    expect(errorsOf(field({ fieldType: "NUMBER", bindsTo: "PROBE_TEMP", maxValue: 4 }))).toEqual([
      { code: "BOUND_FIELD_HAS_RANGE", sequence: 1 },
    ]);
  });

  test("DUPLICATE_BINDING", () => {
    const first = field({ fieldType: "DATE", bindsTo: "BEST_BEFORE" });
    const second = field({ sequence: 2, fieldType: "DATE", bindsTo: "BEST_BEFORE" });
    expect(errorsOf(first, second)).toEqual([{ code: "DUPLICATE_BINDING", sequence: 2 }]);
  });

  test("DUPLICATE_SEQUENCE", () => {
    expect(errorsOf(check, field({ label: { en: "Seal intact" } }))).toEqual([
      { code: "DUPLICATE_SEQUENCE", sequence: 1 },
    ]);
  });

  test("BLOCK_ON_UNFAILABLE", () => {
    expect(errorsOf(field({ fieldType: "TEXT", blockingMode: "BLOCK" }))).toEqual([
      { code: "BLOCK_ON_UNFAILABLE", sequence: 1 },
    ]);
  });

  test("an option value with a quote is valid", () => {
    const quoted = [
      { value: "Grade 'A'", label: { en: "Grade 'A'" }, passes: true },
      { value: "Grade 'C'", label: { en: "Grade 'C'" }, passes: false },
    ];
    expect(errorsOf(field({ fieldType: "SINGLE_SELECT", options: quoted }))).toEqual([]);
  });

  test("eleven visible fields warn; ten do not; hidden fields do not count", () => {
    const many = (n: number) => Array.from({ length: n }, (_, i) => field({ sequence: i + 1 }));
    expect(validateInspectionDraft(many(11)).warnings).toEqual([
      { code: "TOO_MANY_VISIBLE_FIELDS", sequence: null },
    ]);
    expect(validateInspectionDraft(many(10)).warnings).toEqual([]);
    const hiddenEleventh = [...many(10), field({ sequence: 11, isVisible: false })];
    expect(validateInspectionDraft(hiddenEleventh).warnings).toEqual([]);
  });
});

describe("inspectionFieldCanFail", () => {
  const cases: [string, Partial<InspectionFieldDraft>, boolean][] = [
    ["CHECK", { fieldType: "CHECK" }, true],
    ["NUMBER with no bounds", { fieldType: "NUMBER" }, false],
    ["NUMBER with only a maximum", { fieldType: "NUMBER", maxValue: 4 }, true],
    ["NUMBER bound to the probe", { fieldType: "NUMBER", bindsTo: "PROBE_TEMP" }, true],
    ["RATING with no minimum", { fieldType: "RATING" }, false],
    ["RATING with a minimum", { fieldType: "RATING", minValue: 3 }, true],
    [
      "SINGLE_SELECT where every option passes",
      { fieldType: "SINGLE_SELECT", options: grades.map((o) => ({ ...o, passes: true })) },
      false,
    ],
    ["SINGLE_SELECT with a failing option", { fieldType: "SINGLE_SELECT", options: grades }, true],
    ["MULTI_SELECT with a failing option", { fieldType: "MULTI_SELECT", options: grades }, true],
    ["DATE", { fieldType: "DATE" }, false],
    ["TEXT", { fieldType: "TEXT" }, false],
    ["PHOTO", { fieldType: "PHOTO" }, false],
    ["SIGNATURE", { fieldType: "SIGNATURE" }, false],
  ];

  for (const [name, change, expected] of cases) {
    test(`${name} → ${expected}`, () => {
      expect(inspectionFieldCanFail(field(change))).toBe(expected);
    });
  }
});
