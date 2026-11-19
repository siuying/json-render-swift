import { defineCatalog } from "@json-render/core";
import { schema } from "./schema";
import { screenSchema } from "./screen-schema";
import { screenComponentDefinitions } from "./screen-catalog";
import {
  actionDefinitions,
  checkTypeDescriptions,
  componentDefinitions,
} from "./catalog";

// Schema
export {
  schema,
  swiftUIFormRules,
  promptExampleJsonl,
  type SwiftUISchema,
  type SwiftUISpec,
} from "./schema";

// Definitions
export {
  componentDefinitions,
  actionDefinitions,
  validationCheckSchema,
  builtInCheckTypes,
  checkTypeDescriptions,
  bindableProps,
  type BuiltInCheckType,
  type ComponentName,
  type ActionName,
} from "./catalog";

// Screen catalog (opt-in `swiftui-screen`): layout, display, style tokens and modifiers
export {
  screenSchema,
  swiftUIScreenRules,
  screenPromptExampleJsonl,
  type SwiftUIScreenSchema,
} from "./screen-schema";
export {
  screenComponentDefinitions,
  screenBindableProps,
  type ScreenComponentName,
} from "./screen-catalog";
export {
  spacingTokens,
  cornerRadiusTokens,
  colorTokens,
  alignmentTokens,
  styleModifierProps,
  styleModifierNames,
  styleModifierDescriptions,
  withStyleModifiers,
  type StyleModifierName,
} from "./screen-style";

// Spec validation (structural + catalog + per-component props)
export {
  validateSwiftUISpec,
  validateSpecForCatalog,
  autoFixSwiftUISpec,
  autoFixSpecForCatalog,
  type SwiftUISpecIssue,
  type ValidateSpecOptions,
  type SwiftUISpecValidation,
} from "./validate";

// PDF catalog (upstream @json-render/react-pdf definitions)
export {
  pdfSchema,
  pdfCatalog,
  pdfComponentDefinitions,
  pdfDocumentRules,
  pdfNativeRules,
  pdfPromptExampleJsonl,
  type PdfSchema,
  type PdfCatalog,
} from "./pdf";
export {
  chartComponentDefinitions,
  pdfChartComponentDefinitions,
  chartRules,
} from "./charts";
export {
  pdfFormComponentDefinitions,
  pdfFormFieldTypes,
  pdfFormRules,
} from "./pdf-forms";

/**
 * The SwiftUI forms catalog: every component and action the native runtime renders.
 */
export const catalog = defineCatalog(schema, {
  components: componentDefinitions,
  actions: actionDefinitions,
  checkTypes: checkTypeDescriptions,
});

export type SwiftUICatalog = typeof catalog;

/**
 * The SwiftUI screen catalog (`swiftui-screen` in the bridge): general screens built from layout,
 * display and action components plus every forms and chart component, styled with tokens and
 * modifier props. Opt-in; `catalog` (forms) stays the default.
 */
export const screenCatalog = defineCatalog(screenSchema, {
  components: screenComponentDefinitions,
  actions: actionDefinitions,
  checkTypes: checkTypeDescriptions,
});

export type SwiftUIScreenCatalog = typeof screenCatalog;
