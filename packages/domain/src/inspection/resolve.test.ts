import { describe, expect, test } from "vitest";
import { resolveInspectionTemplate, type TemplateCandidate } from "./index";

// MEAT is the parent of POULTRY; the chicken is filed under POULTRY.
const parentOf = new Map<string, string | null>([
  ["MEAT", null],
  ["POULTRY", "MEAT"],
  ["PROVISIONS", null],
]);
const chicken = { id: "CHK", categoryId: "POULTRY" };

const global: TemplateCandidate = {
  templateId: "t-global",
  versionId: "v-global",
  scopeType: "GLOBAL",
  scopeCategoryId: null,
  scopeItemId: null,
};
const meat: TemplateCandidate = {
  templateId: "t-meat",
  versionId: "v-meat",
  scopeType: "CATEGORY",
  scopeCategoryId: "MEAT",
  scopeItemId: null,
};
const poultry: TemplateCandidate = {
  templateId: "t-poultry",
  versionId: "v-poultry",
  scopeType: "CATEGORY",
  scopeCategoryId: "POULTRY",
  scopeItemId: null,
};
const forChicken: TemplateCandidate = {
  templateId: "t-chk",
  versionId: "v-chk",
  scopeType: "ITEM",
  scopeCategoryId: null,
  scopeItemId: "CHK",
};
const forRice: TemplateCandidate = {
  templateId: "t-rice",
  versionId: "v-rice",
  scopeType: "ITEM",
  scopeCategoryId: null,
  scopeItemId: "RICE",
};

describe("resolveInspectionTemplate", () => {
  test("an item-scoped template beats every category", () => {
    expect(resolveInspectionTemplate([global, meat, poultry, forChicken], chicken, parentOf)).toBe(
      forChicken,
    );
  });

  test("the item's own category beats its parent", () => {
    expect(resolveInspectionTemplate([global, meat, poultry], chicken, parentOf)).toBe(poultry);
  });

  test("a parent category applies when the item's category has none", () => {
    expect(resolveInspectionTemplate([global, meat], chicken, parentOf)).toBe(meat);
  });

  test("a global template applies when no category matches", () => {
    expect(resolveInspectionTemplate([global], chicken, parentOf)).toBe(global);
  });

  test("no candidates resolves to null", () => {
    expect(resolveInspectionTemplate([], chicken, parentOf)).toBeNull();
  });

  test("a template for another item is ignored", () => {
    expect(resolveInspectionTemplate([global, forRice], chicken, parentOf)).toBe(global);
  });

  // The schema only forbids a category being its own parent, so a two-step loop is
  // reachable by a data-entry mistake. Resolution must end, not spin.
  test("a category loop terminates", { timeout: 1000 }, () => {
    const loop = new Map<string, string | null>([
      ["MEAT", "POULTRY"],
      ["POULTRY", "MEAT"],
    ]);
    expect(resolveInspectionTemplate([global], chicken, loop)).toBe(global);
  });
});
