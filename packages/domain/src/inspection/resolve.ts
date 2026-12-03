import type { InspectionScope } from "./types";

/**
 * A form that could apply. The caller passes only active templates that have a
 * published version — a template switched on with nothing published asks nothing, and
 * skipping it lets the next most specific form apply instead.
 */
export interface TemplateCandidate {
  templateId: string;
  versionId: string;
  scopeType: InspectionScope;
  scopeCategoryId: string | null;
  scopeItemId: string | null;
}

/**
 * How far up the category tree resolution will climb.
 *
 * The schema forbids a category being its own parent but not a longer loop, so a
 * data-entry mistake can make the tree circular. Ten levels is far deeper than any real
 * hotel's item master, and a bound means a loop ends at the global form rather than
 * spinning. `app.resolve_inspection_version` uses the same cap.
 */
export const MAX_CATEGORY_DEPTH = 10;

/**
 * Which form applies to an item — PRD section 4 Gate 3a, most specific wins.
 *
 * The item's own form; else its category's, then each parent's upward; else the
 * property-wide form; else none, and the line falls back to the non-negotiable floor,
 * which is never removable.
 */
export function resolveInspectionTemplate(
  candidates: readonly TemplateCandidate[],
  item: { id: string; categoryId: string },
  parentOf: ReadonlyMap<string, string | null>,
): TemplateCandidate | null {
  const forItem = candidates.find((c) => c.scopeType === "ITEM" && c.scopeItemId === item.id);
  if (forItem) return forItem;

  let category: string | null = item.categoryId;
  for (let depth = 0; category !== null && depth < MAX_CATEGORY_DEPTH; depth++) {
    const at: string = category;
    const forCategory = candidates.find(
      (c) => c.scopeType === "CATEGORY" && c.scopeCategoryId === at,
    );
    if (forCategory) return forCategory;
    category = parentOf.get(at) ?? null;
  }

  return candidates.find((c) => c.scopeType === "GLOBAL") ?? null;
}
