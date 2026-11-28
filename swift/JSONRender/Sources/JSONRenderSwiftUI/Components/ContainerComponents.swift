import SwiftUI

/// `Form` — `title`, `subtitle`. A `Form` nested inside another renders its children inline.
///
/// In the forms catalog a `Form` is the screen: it always sets the navigation title and subtitle,
/// to empty strings when it has none. In the screen catalog the screen it is on (a pushed
/// destination, a sheet, a stack) has its own title, so a `Form` sets them only when it has them.
struct FormComponent: View {
    let context: ComponentContext
    var variant: CatalogVariant = .forms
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
            .modifier(FormTitles(title: context.props.string("title"), subtitle: context.props.string("subtitle"), variant: variant))
        }
    }
}

/// A `Form`'s navigation title and subtitle (``FormComponent``).
private struct FormTitles: ViewModifier {
    let title: String?
    let subtitle: String?
    let variant: CatalogVariant

    func body(content: Content) -> some View {
        switch variant {
        case .forms:
            content
                .navigationTitle(title ?? "")
                .navigationSubtitle(subtitle ?? "")
        case .screen:
            // An unset one leaves the screen's title alone. A title appearing while streaming
            // rebuilds the form once, like a screen's (values live in the session).
            content.modifier(OptionalTitles(title: title, subtitle: subtitle))
        }
    }
}

private struct OptionalTitles: ViewModifier {
    let title: String?
    let subtitle: String?

    func body(content: Content) -> some View {
        if let title {
            if let subtitle {
                content.navigationTitle(title).navigationSubtitle(subtitle)
            } else {
                content.navigationTitle(title)
            }
        } else if let subtitle {
            content.navigationSubtitle(subtitle)
        } else {
            content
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
