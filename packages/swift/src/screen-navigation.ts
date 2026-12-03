import { z } from "zod";
import { actionDefinitions } from "./catalog";

// =============================================================================
// App structure for the `swiftui-screen` catalog: stack navigation, tabs, a
// sidebar, sheets and toolbars. Navigation is state: a stack's path, the
// selected tab and whether a sheet is presented live at state paths the spec
// binds, and the navigation actions are writes to them.
// =============================================================================

const titleDisplayMode = z.enum(["automatic", "inline", "large"]).nullish();

/** One entry of a NavigationStack's path. */
export const navigationPathEntry = z.object({
  id: z.string(),
  route: z.string(),
  params: z.record(z.string(), z.unknown()).nullish(),
});

export const navigationComponentDefinitions = {
  NavigationStack: {
    props: z.object({
      path: z.array(navigationPathEntry).nullish(),
      title: z.string().nullish(),
      titleDisplayMode,
    }),
    slots: ["default"],
    description:
      'Stack navigation (push and pop). Bind path to a state array: "path": { "$bindState": "/nav/homePath" }, seeded []. Its children are the root screen, plus one NavigationDestination child per route; pushing a route shows that destination on top. title names the root screen. Inside a TabView, give each tab its own NavigationStack and path.',
    example: { path: { $bindState: "/nav/homePath" }, title: "Inbox" },
  },

  NavigationDestination: {
    props: z.object({
      route: z.string(),
      title: z.string().nullish(),
      titleDisplayMode,
    }),
    slots: ["default"],
    description:
      'A screen of its NavigationStack (a child of it), shown when route is pushed. Inside it, { "$item": "params/id" } reads the params it was pushed with ({ "$item": "params" } is all of them) and ${params/name} works in $template. Each push is its own screen: typed text, errors and running actions are dropped when it is popped.',
    example: { route: "message", title: { $item: "params/subject" } },
  },

  NavigationLink: {
    props: z.object({
      route: z.string(),
      params: z.record(z.string(), z.unknown()).nullish(),
      stack: z.string().nullish(),
      label: z.string().nullish(),
      systemImage: z.string().nullish(),
    }),
    slots: ["default"],
    events: ["press", "longPress"],
    description:
      'Pushes route onto the nearest NavigationStack (or the stack whose key is stack) with params, e.g. a List row: { "route": "message", "params": { "id": { "$item": "id" }, "subject": { "$item": "subject" } } }. Its children are its label (else label / systemImage); in a List it shows a disclosure chevron. on.press runs before the push; on.longPress runs instead of the push when it is held down.',
    example: { route: "message", label: "Open", params: { id: { $item: "id" } } },
  },

  NavigationSplitView: {
    props: z.object({
      style: z.enum(["automatic", "balanced", "prominentDetail"]).nullish(),
    }),
    slots: ["default"],
    description:
      "Sidebar navigation for iPad and Mac (collapses to a stack on iPhone). Children: the sidebar (a List with selection bound to state), then the detail; with three children the middle one is a content column. The detail shows what the selection names, e.g. a VStack with \"repeat\" over the items filtered by { \"$item\": \"id\", \"eq\": { \"$state\": \"/ui/selectedId\" } }.",
    example: { style: "balanced" },
  },

  TabView: {
    props: z.object({
      selection: z.union([z.string(), z.number()]).nullish(),
    }),
    slots: ["default"],
    description:
      'Tabs (a tab bar on iPhone). Children are Tabs; bind selection with { "$bindState": "/nav/tab" } (seeded with the first tab\'s value) to read or set the selected tab. Every tab keeps its state while another is shown.',
    example: { selection: { $bindState: "/nav/tab" } },
  },

  Tab: {
    props: z.object({
      title: z.string(),
      systemImage: z.string().nullish(),
      badge: z.union([z.string(), z.number()]).nullish(),
      value: z.union([z.string(), z.number()]).nullish(),
    }),
    slots: ["default"],
    description:
      "One tab of a TabView: title, an SF Symbol, an optional badge (a count or short text) and value, what selection stores (the element key by default). Its child is the tab's screen, usually a NavigationStack.",
    example: { title: "Inbox", systemImage: "tray", value: "inbox", badge: 3 },
  },

  Sheet: {
    props: z.object({
      isPresented: z.boolean().nullish(),
      item: z.record(z.string(), z.unknown()).nullish(),
      title: z.string().nullish(),
      titleDisplayMode,
      detents: z.array(z.enum(["medium", "large"])).nullish(),
      style: z.enum(["sheet", "fullScreenCover", "popover"]).nullish(),
    }),
    slots: ["default"],
    description:
      'A modal screen with its own title and toolbar, shown while isPresented ({ "$bindState": "/ui/showEdit" }, seeded false) is true, or while item ({ "$bindState": "/ui/editing" }) is not null. Put it as a child of the screen that presents it; it is not laid out there. Show it with the present action, close it with dismiss (or swipe). Its content (typed text, errors) is dropped when it closes. detents ["medium", "large"] make a half-height sheet on iPhone.',
    example: { isPresented: { $bindState: "/ui/showEdit" }, title: "Edit", detents: ["medium", "large"] },
  },

  ToolbarItem: {
    props: z.object({
      placement: z
        .enum(["automatic", "leading", "trailing", "principal", "bottom", "cancellation", "confirmation"])
        .nullish(),
    }),
    slots: ["default"],
    description:
      'Puts its child (a Button, ShareLink or Menu) in the toolbar of the screen it is a child of (a NavigationStack root, NavigationDestination or Sheet), e.g. placement "trailing" for an Add button, "cancellation" / "confirmation" for a sheet\'s Cancel / Save.',
    example: { placement: "trailing" },
  },

  Menu: {
    props: z.object({
      label: z.string(),
      systemImage: z.string().nullish(),
    }),
    slots: ["default"],
    description:
      'A button that opens a menu of its children (Buttons, ShareLinks, Dividers), e.g. in a ToolbarItem: { "label": "More", "systemImage": "ellipsis.circle" }.',
    example: { label: "More", systemImage: "ellipsis.circle" },
  },
};

/** Props the native runtime binds two-way, by navigation component. */
export const navigationBindableProps: Record<string, string[]> = {
  NavigationStack: ["path"],
  TabView: ["selection"],
  Sheet: ["isPresented", "item"],
};

/**
 * Actions of the screen catalog: the forms actions (with a scoped `submit`) plus the navigation
 * actions, each a validated write to the navigation state.
 */
export const screenActionDefinitions = {
  ...actionDefinitions,

  submit: {
    params: z.object({
      data: z.unknown(),
      scope: z.string().nullish(),
    }),
    description:
      'Validate the visible fields of the screen the button is on: the Sheet, pushed screen (NavigationDestination), Tab or split-view column it is in, else the whole app (a Form is not a boundary). Fields on other screens and in tabs not shown are skipped. If any fail, show the errors and stop. Otherwise send data to the app. Params: { "data": { "$state": "/form" } }; scope: an element key (a Form or Section included) to validate only that element\'s fields, e.g. when one screen has two forms with their own submit buttons.',
  },

  push: {
    params: z.object({
      route: z.string(),
      params: z.record(z.string(), z.unknown()).nullish(),
      stack: z.string().nullish(),
      id: z.string().nullish(),
    }),
    description:
      'Show the NavigationDestination for route on top of the nearest NavigationStack (or stack, its element key). Params: { "route": "contact", "params": { "id": { "$item": "id" } } }. id optionally names the new path entry (generated when absent); an id already on the path is refused.',
  },

  pop: {
    params: z.object({
      count: z.number().int().positive().nullish(),
      stack: z.string().nullish(),
    }),
    description: "Go back one screen (or count screens) in the nearest NavigationStack.",
  },

  popToRoot: {
    params: z.object({
      stack: z.string().nullish(),
    }),
    description: "Go back to the root screen of the nearest NavigationStack.",
  },

  selectTab: {
    params: z.object({
      tab: z.union([z.string(), z.number()]),
      tabView: z.string().nullish(),
    }),
    description: 'Switch to the Tab whose value is tab. Params: { "tab": "settings" }.',
  },

  present: {
    params: z.object({
      sheet: z.string(),
      item: z.record(z.string(), z.unknown()).nullish(),
    }),
    description:
      'Show the Sheet whose element key is sheet (pass item for a Sheet bound with item). Params: { "sheet": "edit-sheet" }.',
  },

  dismiss: {
    params: z.object({
      sheet: z.string().nullish(),
    }),
    description:
      "Close the Sheet the button is in (or the one named sheet); on a pushed screen outside a sheet, go back from it.",
  },
};
