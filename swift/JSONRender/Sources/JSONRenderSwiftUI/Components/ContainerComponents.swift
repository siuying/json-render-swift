import SwiftUI

/// `Form` — `title`, `subtitle`. A `Form` nested inside another renders its children inline.
struct FormComponent: View {
    let context: ComponentContext
    @Environment(\.jsonRenderInsideForm) private var insideForm

    nonisolated static let contract = ComponentContract(props: ["title": [], "subtitle": []], acceptsChildren: true)

    var body: some View {
        if insideForm {
            context.children
        } else {
            Form {
                context.children
            }
            .environment(\.jsonRenderInsideForm, true)
            .navigationTitle(context.props.string("title") ?? "")
            .navigationSubtitle(context.props.string("subtitle") ?? "")
        }
    }
}

/// `Section` — `header`, `footer`.
struct SectionComponent: View {
    let context: ComponentContext

    nonisolated static let contract = ComponentContract(props: ["header": [], "footer": []], acceptsChildren: true)

    var body: some View {
        Section {
            context.children
        } header: {
            if let header = context.props.string("header") { Text(header) }
        } footer: {
            if let footer = context.props.string("footer") { Text(footer) }
        }
    }
}

/// `VStack` — `spacing` (points; a spacing token too in screens), `alignment`
/// (leading/center/trailing).
struct VStackComponent: View {
    let context: ComponentContext
    let variant: CatalogVariant
    @Environment(\.jsonRenderTheme) private var theme

    nonisolated static let formsContract = ComponentContract(
        props: ["spacing": [], "alignment": HorizontalAlignmentToken.names], acceptsChildren: true
    )
    nonisolated static let screenContract = formsContract.adding(["spacing": SpacingToken.names])

    var body: some View {
        VStack(
            alignment: context.props.enum("alignment", as: HorizontalAlignmentToken.self)?.alignment ?? .center,
            spacing: context.props.stackSpacing(variant, theme: theme)
        ) {
            context.children
        }
    }
}

/// `HStack` — `spacing` (points; a spacing token too in screens), `alignment` (top/center/bottom).
struct HStackComponent: View {
    let context: ComponentContext
    let variant: CatalogVariant
    @Environment(\.jsonRenderTheme) private var theme

    nonisolated static let formsContract = ComponentContract(
        props: ["spacing": [], "alignment": VerticalAlignmentToken.names], acceptsChildren: true
    )
    nonisolated static let screenContract = formsContract.adding(["spacing": SpacingToken.names])

    var body: some View {
        HStack(
            alignment: context.props.enum("alignment", as: VerticalAlignmentToken.self)?.alignment ?? .center,
            spacing: context.props.stackSpacing(variant, theme: theme)
        ) {
            context.children
        }
    }
}

private extension Props {
    /// Stack `spacing`: points in forms, a spacing token or points in screens.
    func stackSpacing(_ variant: CatalogVariant, theme: JSONRenderTheme) -> CGFloat? {
        switch variant {
        case .forms: double("spacing").map { CGFloat($0) }
        case .screen: spacing("spacing", theme: theme)
        }
    }
}
