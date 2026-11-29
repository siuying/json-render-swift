import SwiftUI

extension ComponentRegistry {
    /// Native SwiftUI renderers for every component in the `swiftui-screen` catalog: layout
    /// (`ScrollView`, stacks, `Grid`, `Card`, …), collections (`List`, lazy stacks and
    /// `LazyVGrid`), display (`Markdown`, `Link`, `Image`, `Badge`, `WebView`, `Map`, …),
    /// `Button`, `ShareLink`, app structure (`NavigationStack`, `TabView`, `NavigationSplitView`, `Sheet`,
    /// `ToolbarItem`, `Menu`), interactions (`ContextMenu`, `SwipeActions`), and every forms and chart component. It applies the screen style modifier
    /// props (``appliesStyleModifiers``), with tokens resolved through ``JSONRenderTheme``, and
    /// gives the sessions it renders screen semantics (``hasScreenSemantics``).
    ///
    /// ```swift
    /// JSONRenderView(session: session)
    ///     .jsonRenderRegistry(.screen)
    /// ```
    public static let screen: ComponentRegistry = {
        var registry = ComponentRegistry.standard
        registry.appliesStyleModifiers = true
        registry.hasScreenSemantics = true

        // Forms components with screen-only props.
        registry.register("VStack", contract: VStackComponent.screenContract) { VStackComponent(context: $0, variant: .screen) }
        registry.register("HStack", contract: HStackComponent.screenContract) { HStackComponent(context: $0, variant: .screen) }
        registry.register("Text", contract: TextComponent.screenContract) { TextComponent(context: $0, variant: .screen) }
        registry.register("Button", contract: ButtonComponent.screenContract) { ButtonComponent(context: $0, variant: .screen) }
        registry.register("Form", contract: FormComponent.contract) { FormComponent(context: $0, variant: .screen) }
        registry.register("Picker", contract: PickerComponent.contract) { PickerComponent(context: $0, variant: .screen) }

        // Layout.
        registry.register("ScrollView", contract: ScrollViewComponent.contract) { ScrollViewComponent(context: $0) }
        registry.register("ZStack", contract: ZStackComponent.contract) { ZStackComponent(context: $0) }
        registry.register("Grid", contract: GridComponent.contract) { GridComponent(context: $0) }
        registry.register("GridRow", contract: GridRowComponent.contract) { GridRowComponent(context: $0) }
        registry.register("Spacer", contract: SpacerComponent.contract) { SpacerComponent(context: $0) }
        registry.register("Card", contract: CardComponent.contract, stylesItself: true) { CardComponent(context: $0) }
        registry.register("DisclosureGroup", contract: DisclosureGroupComponent.contract) {
            DisclosureGroupComponent(context: $0)
        }

        // Collections.
        registry.register("List", contract: ListComponent.contract) { ListComponent(context: $0) }
        registry.register("LazyVStack", contract: LazyVStackComponent.contract) { LazyVStackComponent(context: $0) }
        registry.register("LazyHStack", contract: LazyHStackComponent.contract) { LazyHStackComponent(context: $0) }
        registry.register("LazyVGrid", contract: LazyVGridComponent.contract) { LazyVGridComponent(context: $0) }

        // Display.
        registry.register("Markdown", contract: MarkdownComponent.contract) { MarkdownComponent(context: $0) }
        registry.register("Link", contract: LinkComponent.contract) { LinkComponent(context: $0) }
        registry.register("Label", contract: LabelComponent.contract) { LabelComponent(context: $0) }
        registry.register("Icon", contract: IconComponent.contract) { IconComponent(context: $0) }
        registry.register("Image", contract: ImageComponent.contract) { ImageComponent(context: $0) }
        registry.register("Badge", contract: BadgeComponent.contract) { BadgeComponent(context: $0) }
        registry.register("ProgressView", contract: ProgressViewComponent.contract) { ProgressViewComponent(context: $0) }
        registry.register("WebView", contract: WebViewComponent.contract) { WebViewComponent(context: $0) }
        registry.register("Map", contract: MapComponent.contract) { MapComponent(context: $0) }

        // App structure: navigation, tabs, sidebar and presentation (``NavigationElements``).
        registry.register("NavigationStack", contract: NavigationStackComponent.contract) { NavigationStackComponent(context: $0) }
        registry.register("NavigationDestination", contract: NavigationDestinationComponent.contract) {
            NavigationDestinationComponent(context: $0)
        }
        registry.register("NavigationLink", contract: NavigationLinkComponent.contract) { NavigationLinkComponent(context: $0) }
        registry.register("NavigationSplitView", contract: NavigationSplitViewComponent.contract) {
            NavigationSplitViewComponent(context: $0)
        }
        registry.register("TabView", contract: TabViewComponent.contract) { TabViewComponent(context: $0) }
        registry.register("Tab", contract: TabComponent.contract) { TabComponent(context: $0) }
        registry.register("Sheet", contract: SheetComponent.contract) { SheetComponent(context: $0) }
        registry.register("ToolbarItem", contract: ToolbarItemComponent.contract) { ToolbarItemComponent(context: $0) }
        registry.register("Menu", contract: MenuComponent.contract) { MenuComponent(context: $0) }

        registry.register("ShareLink", contract: ShareLinkComponent.contract) { ShareLinkComponent(context: $0) }

        // Interactions attached to their parent: a context menu, a List row's swipe buttons.
        registry.register("ContextMenu", contract: ContextMenuComponent.contract, stylesItself: true) {
            ContextMenuComponent(context: $0)
        }
        registry.register("SwipeActions", contract: SwipeActionsComponent.contract, stylesItself: true) {
            SwipeActionsComponent(context: $0)
        }
        return registry
    }()
}
