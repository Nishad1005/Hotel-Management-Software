export {
  INSPECTION_BINDINGS,
  INSPECTION_FIELD_TYPES,
  INSPECTION_MANDATORY_MODES,
  INSPECTION_OUTCOMES,
  INSPECTION_RESULT_STATUSES,
  INSPECTION_SCOPES,
  NOT_CAPTURED_OFFLINE,
} from "./types";
export type {
  InspectionAnswer,
  InspectionBinding,
  InspectionFieldDraft,
  InspectionFieldRule,
  InspectionFieldType,
  InspectionLineDecision,
  InspectionMandatoryMode,
  InspectionOutcome,
  InspectionResultForOutcome,
  InspectionResultStatus,
  InspectionScope,
  LineFacts,
  LocalizedLabel,
  SelectOption,
} from "./types";
export { inspectionAnswerRequired, inspectionFieldStatus, inspectionLineOutcome } from "./evaluate";
export { MAX_CATEGORY_DEPTH, resolveInspectionTemplate } from "./resolve";
export type { TemplateCandidate } from "./resolve";
export {
  inspectionFieldCanFail,
  validateInspectionDraft,
  VISIBLE_FIELD_WARNING_THRESHOLD,
} from "./validate";
export type { InspectionDraftIssue, InspectionDraftIssueCode } from "./validate";
