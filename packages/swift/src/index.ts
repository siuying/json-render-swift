import { defineCatalog } from "@json-render/core";
import { schema } from "./schema";
import { screenSchema } from "./screen-schema";
import { screenComponentDefinitions } from "./screen-catalog";
import { screenActionDefinitions } from "./screen-navigation";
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

// Screen catalog (opt-in `swiftui-screen`): layout, display, lists, navigation, style tokens and modifiers
export {
  screenSchema,
  swiftUIScreenRules,
  screenPromptExampleJsonl,
  type SwiftUIScreenSchema,
} from "./screen-schema";
export {
  screenComponentDefinitions,
  screenBindableProps,
  lifecycleEvents,
  type ScreenComponentName,
} from "./screen-catalog";
export {
  navigationComponentDefinitions,
  navigationBindableProps,
  navigationPathEntry,
  screenActionDefinitions,
} from "./screen-navigation";
export {
  spacingTokens,
  cornerRadiusTokens,
  colorTokens,
  alignmentTokens,
  animationTokens,
  transitionTokens,
  borderWidthTokens,
  shadowTokens,
  animationDurationRange,
  frameSizeRange,
  borderWidthRange,
  aspectRatioRange,
  offsetRange,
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
 * The SwiftUI screen catalog (`swiftui-screen` in the bridge): app screens built from layout,
 * display, list and navigation components (stacks, tabs, a sidebar, sheets, toolbars) plus every
 * forms and chart component, styled with tokens and modifier props, with the navigation actions
 * and a screen-scoped `submit`. Opt-in; `catalog` (forms) stays the default.
 */
export const screenCatalog = withRepeatJsonSchema(
  defineCatalog(screenSchema, {
    components: screenComponentDefinitions,
    actions: screenActionDefinitions,
    checkTypes: checkTypeDescriptions,
  }),
);

/**
 * States `repeat.statePath` exactly in the catalog's JSON Schema: a JSON Pointer string or
 * `{ "$item": "field" }`, as the prompt teaches it (the schema builder has no union type, so the
 * spec grammar declares it as any value).
 */
function withRepeatJsonSchema<T extends { jsonSchema(options?: { strict?: boolean }): object }>(catalog: T): T {
  const coreJsonSchema = catalog.jsonSchema.bind(catalog);
  catalog.jsonSchema = (options) => {
    const schema = coreJsonSchema(options) as {
      properties?: { elements?: { additionalProperties?: { properties?: { repeat?: { properties?: Record<string, unknown> } } } } };
    };
    const repeat = schema.properties?.elements?.additionalProperties?.properties?.repeat;
    if (repeat?.properties?.statePath) {
      repeat.properties.statePath = {
        anyOf: [
          { type: "string" },
          { type: "object", properties: { $item: { type: "string" } }, required: ["$item"], additionalProperties: false },
        ],
      };
    }
    return schema;
  };
  return catalog;
}

export type SwiftUIScreenCatalog = typeof screenCatalog;
