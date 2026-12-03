import { z } from "zod";
import { bindableProps, componentDefinitions as formComponents } from "./catalog";
import { chartComponentDefinitions } from "./charts";
import { navigationBindableProps, navigationComponentDefinitions } from "./screen-navigation";
import {
  alignmentToken,
  colorToken,
  spacingValue,
  withStyleModifiers,
} from "./screen-style";

// =============================================================================
// The `swiftui-screen` catalog: general screens built from layout, display and
// action components, plus every forms and chart component. Every component also
// accepts the style modifier props (src/screen-style.ts).
// =============================================================================

const textStyle = formComponents.Text.props.shape.style;
const horizontalAlignment = z.enum(["leading", "center", "trailing"]).nullish();
const verticalAlignment = z.enum(["top", "center", "bottom"]).nullish();
const spacing = spacingValue.nullish();

/** Layout containers. */
const layoutComponents = {
  ScrollView: {
    props: z.object({
      axis: z.enum(["vertical", "horizontal"]).nullish(),
      spacing,
      showsIndicators: z.boolean().nullish(),
    }),
    slots: ["default"],
    description:
      "Scrolls its children, stacked along axis (vertical by default) with spacing. Use it as the root of any screen that can be taller than the display, usually with one VStack child; a horizontal ScrollView holds a row of Cards.",
    example: { axis: "vertical" },
  },

  // The forms stacks, with token-aware spacing.
  VStack: {
    props: formComponents.VStack.props.extend({ spacing }),
    slots: ["default"],
    description:
      'Stacks children vertically. spacing is a spacing token ("md") or points; alignment places narrower children.',
    example: { spacing: "md", alignment: "leading", padding: "lg" },
  },

  HStack: {
    props: formComponents.HStack.props.extend({ spacing }),
    slots: ["default"],
    description:
      "Stacks children horizontally, e.g. an Icon beside a title, or two Buttons. Add a Spacer to push the following children to the trailing edge.",
    example: { spacing: "sm" },
  },

  ZStack: {
    props: z.object({
      alignment: alignmentToken.nullish(),
    }),
    slots: ["default"],
    description:
      "Overlays children back to front (first child at the back), e.g. a Badge over an Image with alignment \"topTrailing\".",
    example: { alignment: "bottomLeading" },
  },

  Grid: {
    props: z.object({
      horizontalSpacing: spacing,
      verticalSpacing: spacing,
      alignment: alignmentToken.nullish(),
    }),
    slots: ["default"],
    description:
      "Aligns cells in rows and columns. Children are GridRows; their cells line up in columns (a non-GridRow child spans the whole width). Use for 2x2 stat Cards or label/value tables.",
    example: { horizontalSpacing: "md", verticalSpacing: "md" },
  },

  GridRow: {
    props: z.object({
      alignment: verticalAlignment,
    }),
    slots: ["default"],
    description: "One row of a Grid; each child is a cell. Only valid as a child of Grid.",
  },

  Spacer: {
    props: z.object({
      minLength: spacing,
    }),
    description:
      "Flexible empty space inside a VStack or HStack that pushes its siblings apart.",
  },

  Card: {
    props: z.object({
      spacing,
      alignment: horizontalAlignment,
    }),
    slots: ["default"],
    events: ["press", "longPress"],
    description:
      'Groups related content: stacks children vertically (leading, spacing "sm" by default) and fills the available width, on a "surface" background with "md" padding and "lg" cornerRadius; padding, background and cornerRadius override those. With on.press the whole card is tappable; then do not put Buttons or inputs inside it. on.longPress runs when it is held down; a ContextMenu child shows a menu instead.',
    example: { spacing: "sm" },
  },

  DisclosureGroup: {
    props: z.object({
      label: z.string(),
      isExpanded: z.boolean().nullish(),
    }),
    slots: ["default"],
    description:
      'A label that expands to reveal its children, e.g. details or FAQs. Collapsed by default; bind isExpanded with { "$bindState": "/ui/detailsExpanded" } to set or read it.',
    example: {
      label: "Shipping details",
      isExpanded: { $bindState: "/ui/shippingExpanded" },
    },
  },

  Divider: {
    props: z.object({}),
    description:
      "Thin separator line: horizontal in a VStack, vertical in an HStack.",
  },
};

/** Collections. Their rows usually come from `repeat` on the collection itself. */
const collectionComponents = {
  List: {
    props: z.object({
      style: z.enum(["automatic", "plain", "inset", "grouped"]).nullish(),
      selection: z.union([z.string(), z.number()]).nullish(),
    }),
    slots: ["default"],
    events: ["press", "longPress", "delete", "refresh", "endReached"],
    description:
      'A scrolling list of rows (SwiftUI List); it scrolls by itself, so use it as the root and never inside a ScrollView or stack. Each child is a row; Section children group rows under a header. Put "repeat" on the List (or on a Section inside it) for one row per item. With on.press a row is tappable and $item / $index in the params are the tapped row\'s; bind selection with { "$bindState": "/ui/selectedId" } to highlight one row and store its repeat key value (its index without a key). on.longPress runs when a row is held down (same $item / $index). on.delete adds swipe-to-delete (params use the swiped row\'s $index); give a row more swipe buttons with SwipeActions children of the row element, and a menu with a ContextMenu child. on.refresh runs on pull to refresh; on.endReached runs when the last row appears (load more). style "automatic" (default), "inset", "plain" or "grouped".',
    example: { style: "inset", selection: { $bindState: "/ui/selectedId" } },
  },

  LazyVStack: {
    props: z.object({
      spacing,
      alignment: horizontalAlignment,
    }),
    slots: ["default"],
    events: ["endReached"],
    description:
      'A vertical stack that creates rows only as they scroll into view: use it inside a ScrollView for long or growing feeds (with "repeat" on it). on.endReached runs when the last row appears.',
    example: { spacing: "md", alignment: "leading" },
  },

  LazyHStack: {
    props: z.object({
      spacing,
      alignment: verticalAlignment,
    }),
    slots: ["default"],
    events: ["endReached"],
    description:
      'A horizontal stack that creates items only as they scroll into view: use it inside a horizontal ScrollView for carousels (with "repeat" on it). on.endReached runs when the last item appears.',
    example: { spacing: "md" },
  },

  LazyVGrid: {
    props: z.object({
      columns: z.number().int().min(1).max(6).nullish(),
      minColumnWidth: z.number().positive().nullish(),
      spacing,
      alignment: horizontalAlignment,
    }),
    slots: ["default"],
    events: ["endReached"],
    description:
      'A grid that fills rows left to right and creates cells only as they scroll into view: use it inside a ScrollView for galleries and tiles (with "repeat" on it). columns is a fixed column count (1-6); or minColumnWidth (points) fits as many columns as the width allows. Default 2 columns. spacing applies between rows and columns. on.endReached runs when the last cell appears.',
    example: { columns: 2, spacing: "md" },
  },
};

/** Display components. */
const displayComponents = {
  Text: {
    props: z.object({
      content: z.string(),
      style: textStyle,
      weight: z.enum(["regular", "medium", "semibold", "bold"]).nullish(),
      alignment: horizontalAlignment,
      lineLimit: z.number().int().positive().nullish(),
      contentTransition: z.enum(["numericText"]).nullish(),
    }),
    description:
      'Plain text. style is the text style ("largeTitle" ... "footnote"); colour it with the foreground modifier. alignment aligns wrapped lines; lineLimit truncates. content may be { "$template": "Hi ${/user/name}" }. contentTransition "numericText" rolls changing digits (counters, totals) when the change animates.',
    example: {
      content: "Welcome back",
      style: "title",
      weight: "bold",
      foreground: "primary",
    },
  },

  Markdown: {
    props: z.object({
      content: z.string(),
      style: textStyle,
    }),
    description:
      "Inline Markdown: **bold**, _italic_, `code`, ~~strikethrough~~ and [links](https://example.com). Line breaks are kept; no headings, lists or images. Links run the openURL action; use https (or mailto) links, other schemes are not opened.",
    example: {
      content: "By continuing you accept the [terms](https://example.com/terms).",
      style: "footnote",
    },
  },

  Link: {
    props: z.object({
      label: z.string(),
      url: z.string(),
      systemImage: z.string().nullish(),
      style: z.enum(["inline", "bordered", "borderedProminent"]).nullish(),
    }),
    description:
      'A tappable link that opens url (https, or mailto: for email) through the app\'s openURL action, e.g. terms, a help page or a support address. style "inline" (default) is tinted text; "bordered" and "borderedProminent" look like Buttons. systemImage is an SF Symbol shown before the label. A url of another scheme renders disabled. Use Markdown for a link inside a sentence, Link for a link on its own.',
    example: { label: "Terms of service", url: "https://example.com/terms", systemImage: "doc.text" },
  },

  Label: {
    props: z.object({
      title: z.string(),
      systemImage: z.string(),
      style: textStyle,
    }),
    description:
      'An SF Symbol followed by a title, e.g. { "title": "2 guests", "systemImage": "person.2" }.',
    example: { title: "Free delivery", systemImage: "shippingbox" },
  },

  Icon: {
    props: z.object({
      name: z.string(),
      style: textStyle,
    }),
    description:
      'A standalone SF Symbol (name, e.g. "star.fill"), sized like text of the given style. Colour it with foreground.',
    example: { name: "checkmark.circle.fill", style: "title", foreground: "success" },
  },

  Image: {
    props: z.object({
      systemName: z.string().nullish(),
      name: z.string().nullish(),
      url: z.string().nullish(),
      contentMode: z.enum(["fit", "fill"]).nullish(),
    }),
    description:
      'A picture scaled to its frame, from one source: an SF Symbol (systemName), an image bundled with the app (name) or a remote image (url, https only). A url shows a placeholder while it loads; if it fails, the systemName symbol (when also set) or a "photo" symbol. contentMode "fit" (default) shows all of it, "fill" covers the frame; size it with frame (e.g. { "maxWidth": "fill", "maxHeight": 180 }) and round it with cornerRadius.',
    example: {
      systemName: "photo",
      contentMode: "fit",
      frame: { maxWidth: 80, maxHeight: 80 },
    },
  },

  Badge: {
    props: z.object({
      label: z.string(),
      tone: colorToken.nullish(),
    }),
    description:
      'A small capsule tag such as a status ("Shipped") or a count; tone is a colour token (default "accent").',
    example: { label: "New", tone: "success" },
  },

  ProgressView: {
    props: z.object({
      value: z.number().nullish(),
      total: z.number().positive().nullish(),
      label: z.string().nullish(),
      style: z.enum(["linear", "circular"]).nullish(),
    }),
    description:
      "Progress from 0 to total (default 1). Omit value for an indeterminate spinner. style \"linear\" (default when value is set) or \"circular\".",
    example: { value: { $state: "/order/progress" }, label: "Preparing" },
  },

  WebView: {
    props: z.object({
      url: z.string().nullish(),
      html: z.string().nullish(),
      height: z.number().min(50).max(2000).nullish(),
    }),
    description:
      'A web page (url, https only) or fixed HTML (html, at most 100,000 bytes) in a box height points tall (default 300; the page scrolls inside it). Use it sparingly, only for content that exists only as web content: formatted notes as html, or a page the user or the data names. Never invent URLs. Scripts in html never run and html loads nothing from the network (no images, styles or scripts); a url page runs JavaScript only if the app allows it. A link tapped inside it opens through the openURL action. Prefer native components for everything else.',
    example: { html: "<h3>Opening hours</h3><p>Mon–Fri 7:00–18:00</p>", height: 160 },
  },

  Map: {
    props: z.object({
      latitude: z.number().min(-90).max(90),
      longitude: z.number().min(-180).max(180),
      span: z.number().positive().max(180).nullish(),
      markers: z
        .array(
          z.object({
            latitude: z.number().min(-90).max(90),
            longitude: z.number().min(-180).max(180),
            title: z.string().nullish(),
            systemImage: z.string().nullish(),
            tint: colorToken.nullish(),
            id: z.union([z.string(), z.number()]).nullish(),
          }),
        )
        .max(100)
        .nullish(),
      interactive: z.boolean().nullish(),
      style: z.enum(["standard", "hybrid", "imagery"]).nullish(),
      height: z.number().min(80).max(2000).nullish(),
    }),
    events: ["press"],
    description:
      'A map (Apple Maps) centred on latitude / longitude, showing span degrees around it (default 0.05, a few streets; 0.5 a city, 5 a region), height points tall (default 220). markers (at most 100, often { "$state": "/places" }) are pins with a title, an SF Symbol systemImage and a colour token tint. It is a still preview unless interactive is true. style "standard" (default), "hybrid" or "imagery". With on.press, a tapped marker runs it and { "$datum": "/title" } (any marker field, or "/index") reads the tapped marker. It never shows or asks for the user\'s location.',
    example: {
      latitude: 51.5072,
      longitude: -0.1276,
      span: 0.05,
      markers: { $state: "/stores" },
      height: 220,
    },
  },

  LabeledContent: {
    ...formComponents.LabeledContent,
    description:
      'A label with a trailing value on one row, e.g. "Total" / "$42.00". value is often { "$template": ... }.',
  },
};

/** Actions. */
const actionComponents = {
  Button: {
    ...formComponents.Button,
    props: formComponents.Button.props.extend({
      fullWidth: z.boolean().nullish(),
      tint: colorToken.nullish(),
    }),
    events: ["press", "longPress"],
    description:
      'Tappable button; bind on.press to an action. style "borderedProminent" for the primary action, "bordered" for secondary ones. fullWidth: true stretches the button (e.g. a bottom call to action). systemImage is an SF Symbol name. tint is a colour token for the button (a swipe button\'s background). on.longPress runs when it is held down.',
  },

  ShareLink: {
    props: z.object({
      label: z.string().nullish(),
      systemImage: z.string().nullish(),
      url: z.string().nullish(),
      text: z.string().nullish(),
      subject: z.string().nullish(),
      message: z.string().nullish(),
    }),
    description:
      'A button that opens the system share sheet with one item: url (an https link) or text (at most 4000 characters), never both. subject and message go with it where the receiving app uses them (an email subject and body). label defaults to "Share" and systemImage to "square.and.arrow.up". Put it in a ToolbarItem, a Menu or a ContextMenu, or on its own in a stack. A url other than https (unless the app allows more), or text over the limit, renders it disabled.',
    example: { label: "Share store", url: { $state: "/store/url" }, subject: { $state: "/store/name" } },
  },

  ContextMenu: {
    props: z.object({}),
    slots: ["default"],
    description:
      'A menu shown when its parent is held down (a Card, a stack, a NavigationLink or a List row). Its children are Buttons (on.press, role "destructive", systemImage, visible), ShareLinks and Dividers. Put it as a child of the element it belongs to; it is not laid out there. Inside a repeat, $item in the Buttons is the row\'s item. An element with a ContextMenu has no on.longPress.',
  },

  SwipeActions: {
    props: z.object({
      edge: z.enum(["trailing", "leading"]).nullish(),
      allowsFullSwipe: z.boolean().nullish(),
    }),
    slots: ["default"],
    description:
      'Buttons revealed by swiping a List row: a child of the row element (the element repeated in a List or Section), not laid out there. edge "trailing" (default, swipe left) or "leading" (swipe right). Its children are Buttons with label, systemImage, tint (e.g. "accent", "warning") and role "destructive"; the first one is outermost and, with allowsFullSwipe (default true), runs on a full swipe. Only List rows swipe: in a LazyVStack or VStack use a ContextMenu instead. The List\'s on.delete Delete button comes first on the trailing edge, before these.',
  },
};

/** Forms components, unchanged apart from Form's description. */
const formsComponents = {
  Form: {
    ...formComponents.Form,
    description:
      "A data-entry screen (SwiftUI Form with a navigation title). Children are Sections. Use it only as the root: a Form scrolls by itself, so never put it inside a ScrollView or stack.",
  },
  Section: formComponents.Section,
  TextField: formComponents.TextField,
  SecureField: formComponents.SecureField,
  Toggle: formComponents.Toggle,
  Picker: {
    ...formComponents.Picker,
    props: formComponents.Picker.props.extend({
      options: z.array(
        z.object({
          label: z.string(),
          value: z.union([z.string(), z.number()]),
          systemImage: z.string().nullish(),
        }),
      ),
    }),
    description:
      'Choose one of options; selection holds the chosen value. In a Form: seed it with an option value, or "" plus a "required" check to force a choice. style "segmented" for 2-4 short options, "menu" otherwise. On a screen, a segmented Picker bound to UI state (selection { "$bindState": "/ui/filter" }) switches what the screen shows, e.g. a filter above a list; outside a Form its label is not shown (VoiceOver still reads it). An option\'s systemImage is an SF Symbol: a segment shows the symbol alone (the label is read by VoiceOver), other styles show it before the label.',
    example: {
      label: "Show",
      selection: { $bindState: "/ui/filter" },
      options: [
        { label: "All", value: "all" },
        { label: "Open now", value: "open" },
        { label: "Favourites", value: "favourite", systemImage: "star" },
      ],
      style: "segmented",
    },
  },
  DatePicker: formComponents.DatePicker,
  Stepper: formComponents.Stepper,
  Slider: formComponents.Slider,
};

/**
 * Lifecycle events every laid-out screen component emits: `appear` when it comes on screen,
 * `disappear` when it leaves. Described once in the prompt, not per component.
 */
export const lifecycleEvents = ["appear", "disappear"] as const;

/** Components with no lifecycle events: attached to their parent, never shown in place. */
export const componentsWithoutLifecycle: readonly string[] = ["ContextMenu", "SwipeActions"];

/** `definitions` with the lifecycle events added to every component that is shown in place. */
function withLifecycleEvents<T extends Record<string, object>>(definitions: T): T {
  return Object.fromEntries(
    Object.entries(definitions).map(([name, definition]) => {
      const def = definition as { events?: string[] };
      if (componentsWithoutLifecycle.includes(name)) return [name, def];
      const clash = lifecycleEvents.filter((event) => def.events?.includes(event));
      if (clash.length > 0) {
        throw new Error(`${name} declares ${clash.join(", ")}, which are lifecycle events`);
      }
      return [name, { ...def, events: [...(def.events ?? []), ...lifecycleEvents] }];
    }),
  ) as T;
}

/**
 * Component definitions of the `swiftui-screen` catalog: app structure (navigation, tabs, sidebar,
 * sheets, toolbars), layout, collection, display, action, forms and chart components, each with
 * the style modifier props and (except ContextMenu and SwipeActions) the lifecycle events.
 */
export const screenComponentDefinitions = withLifecycleEvents(withStyleModifiers({
  ...navigationComponentDefinitions,
  ...layoutComponents,
  ...collectionComponents,
  ...displayComponents,
  ...actionComponents,
  ...formsComponents,
  ...chartComponentDefinitions,
}));

export type ScreenComponentName = keyof typeof screenComponentDefinitions;

/**
 * Props the native runtime binds two-way with `{ "$bindState": ptr }`, by component.
 * Shared by the prompt and the Swift contract.
 */
export const screenBindableProps: Partial<Record<ScreenComponentName, string[]>> = {
  ...navigationBindableProps,
  DisclosureGroup: ["isExpanded"],
  List: ["selection"],
  ...bindableProps,
};
