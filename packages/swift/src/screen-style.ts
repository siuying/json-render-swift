import { z } from "zod";

// =============================================================================
// Screen style tokens and modifier props (the `swiftui-screen` catalog).
//
// Styling is a small fixed vocabulary: spacing, corner radius and semantic colour tokens,
// plus a handful of modifier props every screen component accepts. The native renderer
// resolves tokens through a host-themeable `JSONRenderTheme`
// (JSONRenderSwiftUI/Styling/JSONRenderTheme.swift).
// =============================================================================

/** Spacing tokens, smallest first: padding, stack spacing and Spacer lengths. */
export const spacingTokens = ["none", "xs", "sm", "md", "lg", "xl"] as const;

/** Corner radius tokens; `full` is a capsule. */
export const cornerRadiusTokens = ["none", "sm", "md", "lg", "xl", "full"] as const;

/** Semantic colour tokens: text, intent and background/surface levels. */
export const colorTokens = [
  "primary",
  "secondary",
  "accent",
  "success",
  "warning",
  "danger",
  "background",
  "surface",
  "surfaceSecondary",
] as const;

/** Two-dimensional alignment (ZStack, Grid, frame). */
export const alignmentTokens = [
  "topLeading",
  "top",
  "topTrailing",
  "leading",
  "center",
  "trailing",
  "bottomLeading",
  "bottom",
  "bottomTrailing",
] as const;

/**
 * Animation curves for the `animation` modifier; `none` turns animation off inside an animated
 * ancestor.
 */
export const animationTokens = [
  "default",
  "smooth",
  "snappy",
  "bouncy",
  "easeInOut",
  "linear",
  "none",
] as const;

/** How an element enters and leaves when its `visible` rule or its repeat item comes and goes. */
export const transitionTokens = [
  "opacity",
  "scale",
  "slide",
  "moveTop",
  "moveBottom",
  "moveLeading",
  "moveTrailing",
] as const;

/** Bounds of an animation's `duration`, in seconds. */
export const animationDurationRange = { min: 0.05, max: 2 } as const;

export const spacingToken = z.enum(spacingTokens);
export const cornerRadiusToken = z.enum(cornerRadiusTokens);
export const colorToken = z.enum(colorTokens);
export const alignmentToken = z.enum(alignmentTokens);

export const animationToken = z.enum(animationTokens);
export const transitionToken = z.enum(transitionTokens);

/** A curve token, or { curve?, duration? } with the duration in seconds. */
const animation = z.union([
  animationToken,
  z.strictObject({
    curve: animationToken.nullish(),
    duration: z
      .number()
      .min(animationDurationRange.min)
      .max(animationDurationRange.max)
      .nullish(),
  }),
]);

/** A spacing token, or points (stack spacing kept numeric for parity with the forms catalog). */
export const spacingValue = z.union([spacingToken, z.number()]);

const edgePadding = z.strictObject({
  horizontal: spacingToken.nullish(),
  vertical: spacingToken.nullish(),
  top: spacingToken.nullish(),
  bottom: spacingToken.nullish(),
  leading: spacingToken.nullish(),
  trailing: spacingToken.nullish(),
});

/** min/max sizes in points; "fill" takes all the space offered. */
const frame = z.strictObject({
  minWidth: z.number().nullish(),
  maxWidth: z.union([z.number(), z.literal("fill")]).nullish(),
  minHeight: z.number().nullish(),
  maxHeight: z.union([z.number(), z.literal("fill")]).nullish(),
  alignment: alignmentToken.nullish(),
});

/**
 * Modifier props every screen component accepts. The renderer applies them in this order,
 * outside the component: padding, frame, background, cornerRadius (clips), foreground,
 * opacity, accessibility. `animation` and `transition` wrap the element as a whole.
 */
export const styleModifierProps = {
  padding: z.union([spacingToken, edgePadding]).nullish(),
  frame: frame.nullish(),
  background: colorToken.nullish(),
  cornerRadius: cornerRadiusToken.nullish(),
  foreground: colorToken.nullish(),
  opacity: z.number().min(0).max(1).nullish(),
  accessibilityLabel: z.string().nullish(),
  accessibilityHidden: z.boolean().nullish(),
  animation: animation.nullish(),
  transition: transitionToken.nullish(),
};

export type StyleModifierName = keyof typeof styleModifierProps;

/** The modifier prop names, in application order. */
export const styleModifierNames = Object.keys(
  styleModifierProps,
) as StyleModifierName[];

/** How each modifier is described to the LLM. */
export const styleModifierDescriptions: Record<StyleModifierName, string> = {
  padding: `spacing token for every edge, or { horizontal?, vertical?, top?, bottom?, leading?, trailing? } with spacing tokens`,
  frame: `{ minWidth?, maxWidth?, minHeight?, maxHeight?, alignment? }: sizes in points, maxWidth/maxHeight "fill" takes all the space offered; alignment places the content inside the frame`,
  background: "colour token painted behind the element (after padding and frame)",
  cornerRadius: "corner radius token; rounds the background and clips the content",
  foreground: "colour token for text and symbols inside the element",
  opacity: "0 to 1",
  accessibilityLabel: "what VoiceOver reads for the element",
  accessibilityHidden: "true hides decorative elements from VoiceOver",
  animation: `curve token, or { curve?, duration? } with duration in seconds (${animationDurationRange.min} to ${animationDurationRange.max}): state changes inside the element animate (changed values, rows added or removed, children shown or hidden by visible). "none" stops animation inside an animated ancestor`,
  transition: `how the element appears and disappears when its visible rule changes (with the curve of the nearest animated ancestor, else "default") or, for a repeated child, when its item is added or removed (set animation on the repeat element)`,
};

interface DefinitionWithProps {
  props: z.ZodObject<z.ZodRawShape>;
}

/** Definitions whose props also take the style modifiers. */
export type WithStyleModifiers<T extends Record<string, DefinitionWithProps>> = {
  [K in keyof T]: Omit<T[K], "props"> & {
    props: z.ZodObject<T[K]["props"]["shape"] & typeof styleModifierProps>;
  };
};

/**
 * Adds the style modifier props to every definition. Throws when a component already has a
 * prop with a modifier's name, so a modifier never silently changes a component prop.
 */
export function withStyleModifiers<T extends Record<string, DefinitionWithProps>>(
  definitions: T,
): WithStyleModifiers<T> {
  return Object.fromEntries(
    Object.entries(definitions).map(([name, def]) => {
      const clash = styleModifierNames.filter((key) => key in def.props.shape);
      if (clash.length > 0) {
        throw new Error(
          `${name} declares ${clash.join(", ")}, which are screen style modifiers`,
        );
      }
      return [name, { ...def, props: def.props.extend(styleModifierProps) }];
    }),
  ) as unknown as WithStyleModifiers<T>;
}
