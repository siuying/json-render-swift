// =============================================================================
// The native renderer contract of a catalog: per component, the prop keys, the
// string values of enum props, events, children and two-way bindable props.
// scripts/gen-swift-contract.ts writes it as Swift for the Swift tests, which
// compare it with what each native component declares.
// =============================================================================

type ZodLike = { _zod: { def: Record<string, unknown> & { type: string } } };

export interface PropContract {
  name: string;
  /** Accepted string values for enum (or enum-in-union) props; empty otherwise. */
  values: string[];
  /** A sample value of the right shape (an enum's first value, "Sample", 1, true, …). */
  sample: unknown;
}

export interface ObjectPropContract extends PropContract {
  /** Members of the prop's object form (e.g. `padding: { horizontal, … }`). */
  fields: PropContract[];
}

export interface ComponentContract {
  name: string;
  props: PropContract[];
  events: string[];
  acceptsChildren: boolean;
  bindable: string[];
  /** The catalog example merged over every prop's sample (for render tests). */
  sampleProps: Record<string, unknown>;
}

interface ComponentDefinition {
  props: unknown;
  slots?: string[];
  events?: string[];
  example?: unknown;
}

function def(schema: unknown): ZodLike["_zod"]["def"] {
  return (schema as ZodLike)._zod.def;
}

function unwrap(schema: unknown): unknown {
  let current = schema;
  while (["optional", "nullable"].includes(def(current).type)) {
    current = def(current).innerType;
  }
  return current;
}

function options(schema: unknown): unknown[] {
  const inner = unwrap(schema);
  return def(inner).type === "union"
    ? (def(inner).options as unknown[]).map(unwrap)
    : [inner];
}

/** String values of the enum and string-literal forms of a prop, in declaration order. */
export function stringValues(schema: unknown): string[] {
  return options(schema).flatMap((option) => {
    const d = def(option);
    if (d.type === "enum") return Object.values(d.entries as Record<string, string>);
    if (d.type === "literal") {
      return (d.values as unknown[]).filter((v): v is string => typeof v === "string");
    }
    return [];
  });
}

function sample(schema: unknown): unknown {
  const values = stringValues(schema);
  if (values.length > 0) return values[0];
  const option = options(schema)[0];
  switch (def(option).type) {
    case "string":
      return "Sample";
    case "number":
      return 1;
    case "boolean":
      return true;
    case "array":
      return [];
    case "object":
    case "record":
      return {};
    default:
      return null;
  }
}

function shape(schema: unknown): Record<string, unknown> {
  return (schema as { shape?: Record<string, unknown> } | undefined)?.shape ?? {};
}

function propContract(name: string, schema: unknown): PropContract {
  return { name, values: stringValues(schema), sample: sample(schema) };
}

/** A prop with an object form also lists that object's members. */
export function objectPropContract(name: string, schema: unknown): ObjectPropContract {
  const object = options(schema).find((option) => def(option).type === "object");
  return {
    ...propContract(name, schema),
    fields: Object.entries(shape(object)).map(([key, value]) => propContract(key, value)),
  };
}

/**
 * The contract of every component in `definitions`. Props named in `omit` (the screen
 * catalog's style modifiers, described once) are left out of `props` but kept in `sampleProps`;
 * events named in `omitEvents` (the screen catalog's lifecycle events) are left out of `events`.
 */
export function componentContracts(
  definitions: Record<string, ComponentDefinition>,
  bindable: Partial<Record<string, string[]>>,
  omit: ReadonlySet<string> = new Set(),
  omitEvents: ReadonlySet<string> = new Set(),
): ComponentContract[] {
  return Object.entries(definitions).map(([name, definition]) => {
    const props = Object.entries(shape(definition.props))
      .filter(([key]) => !omit.has(key))
      .map(([key, value]) => propContract(key, value));
    const bound = bindable[name] ?? [];
    for (const prop of bound) {
      if (!props.some((p) => p.name === prop)) {
        throw new Error(`${name}: bindable prop "${prop}" is not a prop`);
      }
    }
    const samples = Object.fromEntries(props.map((p) => [p.name, p.sample]));
    const example = (definition.example ?? {}) as Record<string, unknown>;
    return {
      name,
      props,
      events: (definition.events ?? []).filter((event) => !omitEvents.has(event)),
      acceptsChildren: (definition.slots?.length ?? 0) > 0,
      bindable: bound,
      sampleProps: { ...samples, ...example },
    };
  });
}
