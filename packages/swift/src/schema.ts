import { defineSchema } from "@json-render/core";
import type { PromptContext, SchemaBuilder } from "@json-render/core";
import { chartRules } from "./charts";
import {
  actionLines,
  componentLines,
  dynamicValueLines,
  editingLines,
  elementLines,
  examplePatches,
  outputFormatLines,
  ruleLines,
  validationLines,
  visibilityLines,
} from "./prompt-sections";

/**
 * Forms-specific rules. Exposed as `schema.defaultRules` and rendered by the
 * prompt template before any `customRules`.
 */
export const swiftUIFormRules = [
  "The root element is always a Form whose children are Sections. Put every field in a Section with a short header, grouping related fields (e.g. Account, Profile, Preferences).",
  'Bind every input to /form/<camelCaseField> with $bindState (nested paths like /form/address/city are fine) and seed every bound path in /state with a typed initial value: "" for text, true/false for Toggle, a number for Stepper/Slider, an option value for Picker, an ISO date string for DatePicker.',
  'Add checks to every field the user must fill in, with specific, friendly messages. Use validateOn "blur" on TextField/SecureField; leave the default ("submit") elsewhere.',
  'Cross-field checks: a confirm-password field uses { "type": "matches", "args": { "other": { "$state": "/form/password" } } }; an end date uses greaterThan with the start date.',
  'Conditional fields use the element-level "visible" field (e.g. { "$state": "/form/accountType", "eq": "business" }). Still seed their state. Hidden fields are skipped by validation, so they can keep "required".',
  'End the form with a last Section (no header) holding the submit Button: style "borderedProminent", on.press { "action": "submit", "params": { "data": { "$state": "/form" } } }.',
  'Pick the most specific component: SecureField for passwords, TextField with multiline for long answers, Toggle for yes/no, Picker for one-of-many (style "segmented" for 2-4 short options), Stepper for small counts, Slider for ratings and ranges, DatePicker for dates and times.',
  'Set keyboard, contentType and autocapitalization on TextFields to match the data, e.g. email: keyboard "email", contentType "email", autocapitalization "never"; phone: keyboard "phone", contentType "phone".',
  "Put helper text in a Section footer or TextField placeholder instead of extra Text elements. Use LabeledContent or Text with $template for live summaries of entered values.",
  "Use only the components, props and actions listed above. Omit optional props you do not need rather than setting them to null.",
  'Element keys are unique, short and descriptive ("email", "account", "submit-section").',
  ...chartRules,
];

// =============================================================================
// Prompt example (a complete small form, emitted as JSONL)
// =============================================================================

const exampleSpec = {
  root: "form",
  elements: {
    form: {
      type: "Form",
      props: { title: "Join the Beta" },
      children: ["about", "submit-section"],
    },
    about: {
      type: "Section",
      props: {
        header: "About You",
        footer: "We only email you about the beta.",
      },
      children: ["email", "role", "role-other"],
    },
    email: {
      type: "TextField",
      props: {
        label: "Email",
        placeholder: "you@example.com",
        value: { $bindState: "/form/email" },
        keyboard: "email",
        contentType: "email",
        autocapitalization: "never",
        checks: [
          { type: "required", message: "Email is required" },
          { type: "email", message: "Enter a valid email" },
        ],
        validateOn: "blur",
      },
      children: [],
    },
    role: {
      type: "Picker",
      props: {
        label: "I am a",
        selection: { $bindState: "/form/role" },
        options: [
          { label: "Developer", value: "developer" },
          { label: "Designer", value: "designer" },
          { label: "Other", value: "other" },
        ],
        style: "segmented",
      },
      children: [],
    },
    "role-other": {
      type: "TextField",
      props: {
        label: "Your role",
        value: { $bindState: "/form/roleOther" },
        checks: [{ type: "required", message: "Tell us what you do" }],
        validateOn: "blur",
      },
      visible: { $state: "/form/role", eq: "other" },
      children: [],
    },
    "submit-section": {
      type: "Section",
      props: {},
      children: ["submit"],
    },
    submit: {
      type: "Button",
      props: { label: "Request Access", style: "borderedProminent" },
      on: {
        press: { action: "submit", params: { data: { $state: "/form" } } },
      },
      children: [],
    },
  },
  state: { form: { email: "", role: "developer", roleOther: "" } },
};

/** Patch order: root, then elements top-down with each bound field's state right after it. */
const examplePatchList = examplePatches(exampleSpec);

/** The example form shown in the system prompt, as JSONL. Exported for tests. */
export const promptExampleJsonl = examplePatchList
  .map((patch) => JSON.stringify(patch))
  .join("\n");

// =============================================================================
// Prompt template
// =============================================================================

function swiftUIFormPrompt(context: PromptContext): string {
  return [
    context.options.system ??
      "You are a form generator for a native iOS app. You design SwiftUI forms and describe them as a json-render spec.",
    "",
    ...outputFormatLines(
      context,
      "If no form is needed, reply with text only.",
      'The patches build a spec { "root": "<key>", "elements": { "<key>": <element> }, "state": { ... } }. Emit /root first, then elements top-down, adding each field\'s /state/form/<field> patch right after the element bound to it, so the form renders progressively while streaming.',
      promptExampleJsonl,
    ),
    ...elementLines(),
    ...componentLines(context),
    ...dynamicValueLines(
      '- { "$bindState": "/form/email" } - two-way binding. Use on input props: value, isOn, selection.',
      "/form/email",
      "/form/firstName",
    ),
    ...validationLines(context),
    ...visibilityLines("/form/x"),
    ...actionLines(context),
    ...editingLines(
      context,
      'To add a field, add its element, append its key with {"op":"add","path":"/elements/<section>/children/-","value":"<key>"}, and seed its state.',
    ),
    ...ruleLines(context, swiftUIFormRules),
  ].join("\n");
}

// =============================================================================
// Schema
// =============================================================================

/**
 * The spec grammar and catalog shape of the SwiftUI schemas (forms and screens):
 * - Spec: a flat map of elements (type, props, children, visible, on, watch, and with
 *   `repeat: true` the screens' `repeat`) plus initial state
 * - Catalog: components with props schemas, slots, events and examples; actions with params;
 *   and the validation check types described to the LLM
 */
export function swiftUISchemaDefinition(
  s: SchemaBuilder,
  options: { repeat?: boolean } = {},
) {
  return {
    // What the AI-generated SPEC looks like
    spec: s.object({
      /** Root element key */
      root: s.string(),
      /** Flat map of elements by key */
      elements: s.record(
        s.object({
          /** Component type from catalog */
          type: s.ref("catalog.components"),
          /** Component props */
          props: s.propsOf("catalog.components"),
          /** Child element keys (flat reference) */
          children: s.array(s.string()),
          /** Visibility condition */
          visible: { ...s.any(), ...s.optional() },
          /** Event name -> action binding(s) */
          on: { ...s.record(s.any()), ...s.optional() },
          /** State path -> action binding(s) */
          watch: { ...s.record(s.any()), ...s.optional() },
          /**
           * Render children once per item of a state array (screens only):
           * `{ statePath, key? }`. `statePath` is a JSON Pointer or `{ "$item": "field" }` (the
           * builder has no union; the screen catalog's JSON Schema states it exactly, see
           * `withRepeatJsonSchema`), `key` the item field that identifies each item.
           */
          ...(options.repeat
            ? {
                repeat: {
                  ...s.object({ statePath: s.any(), key: { ...s.string(), ...s.optional() } }),
                  ...s.optional(),
                },
              }
            : {}),
        }),
      ),
      /** Initial state model */
      state: { ...s.record(s.any()), ...s.optional() },
    }),

    // What the CATALOG must provide
    catalog: s.object({
      /** Component definitions */
      components: s.map({
        /** Zod schema for component props */
        props: s.zod(),
        /** Use ['default'] for containers that accept children */
        slots: s.array(s.string()),
        /** Event names usable in the element's `on` field */
        events: s.array(s.string()),
        /** Description for AI generation hints */
        description: s.string(),
        /** Example prop values */
        example: s.any(),
      }),
      /** Action definitions */
      actions: s.map({
        /** Zod schema for action params */
        params: s.zod(),
        /** Description for AI generation hints */
        description: s.string(),
      }),
      /** Validation check type -> description for the prompt */
      checkTypes: s.record(s.string()),
    }),
  };
}

/**
 * The schema for @json-render/swift forms: the SwiftUI grammar with the forms prompt.
 */
export const schema = defineSchema(swiftUISchemaDefinition, {
  promptTemplate: swiftUIFormPrompt,
  defaultRules: swiftUIFormRules,
});

/**
 * Type for the SwiftUI schema
 */
export type SwiftUISchema = typeof schema;

/**
 * Infer the spec type from a catalog
 */
export type SwiftUISpec<TCatalog> = typeof schema extends {
  createCatalog: (catalog: TCatalog) => { _specType: infer S };
}
  ? S
  : never;
