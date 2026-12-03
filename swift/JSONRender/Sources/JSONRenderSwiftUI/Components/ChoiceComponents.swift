import SwiftUI

/// `Toggle` — `label`, `isOn`, `disabled`, `checks`, `validateOn`; emits `change`.
struct ToggleComponent: View {
    let context: ComponentContext

    nonisolated static let contract = ComponentContract(
        props: ["label": [], "isOn": [], "disabled": []].merging(validationProps) { $1 },
        events: ["change"],
        bindable: ["isOn"]
    )

    var body: some View {
        let value = context.binding("isOn", finishesEditing: true)
        FieldContainer(context: context) {
            Toggle(
                context.props.string("label") ?? "",
                isOn: Binding(get: { value.wrappedValue == .bool(true) }, set: { value.wrappedValue = .bool($0) })
            )
            .disabled(context.isDisabled)
        }
    }
}

/// `Picker` — `label`, `selection`, `options` (`[{label, value}]`; in the screen catalog also
/// `systemImage`), `style`, `disabled`, `checks`, `validateOn`; emits `change`. A selection
/// matching no option (e.g. `""`) shows a "Select…" placeholder row in list-like styles.
///
/// Screen catalog only: an option's `systemImage` (SF Symbol) shows before its label in menu and
/// list styles; a segmented control shows the symbol alone in its segment (a segment holds an
/// image or a title, not both), with the label as its VoiceOver label. A segmented picker
/// outside a `Form` (a filter above a list, a row of a `List`) has no title above it; its label
/// is still its VoiceOver label.
struct PickerComponent: View {
    let context: ComponentContext
    var variant: CatalogVariant = .forms
    @Environment(\.jsonRenderInsideForm) private var insideForm

    nonisolated static let contract = ComponentContract(
        props: [
            "label": [], "selection": [], "options": [],
            "style": ["menu", "segmented", "inline", "wheel", "navigationLink"], "disabled": [],
        ].merging(validationProps) { $1 },
        events: ["change"],
        bindable: ["selection"]
    )

    struct Option {
        let label: String
        let value: JSONValue
        /// An SF Symbol shown with (or, in a segment, instead of) the label; screen catalog only.
        let systemImage: String?
    }

    var body: some View {
        let value = context.binding("selection", finishesEditing: true)
        let current = value.wrappedValue ?? .null
        let options = self.options
        let style = context.props.string("style")
        let label = context.props.string("label") ?? ""
        FieldContainer(context: context) {
            if showsFieldTitle { FieldTitle(text: label) }
            Picker(label, selection: Binding(get: { current }, set: { value.wrappedValue = $0 })) {
                if style != "segmented", !options.contains(where: { $0.value == current }) {
                    Text("Select…").tag(current)
                }
                ForEach(options.indices, id: \.self) { index in
                    OptionLabel(option: options[index], segmented: style == "segmented")
                        .tag(options[index].value)
                }
            }
            .modifier(PickerStyleModifier(style: style))
            .disabled(context.isDisabled)
            .accessibilityLabel(label)
        }
    }

    /// Segmented pickers don't display their label (notably inside a Form), so a title is
    /// shown above them like text fields: always in the forms catalog, and inside a `Form` in the
    /// screen catalog. Elsewhere on a screen a segmented control is a filter or a view switch,
    /// whose options say what it does.
    var showsFieldTitle: Bool {
        guard context.props.string("style") == "segmented" else { return false }
        return variant == .forms || insideForm
    }

    var options: [Option] {
        (context.props.array("options") ?? []).compactMap { option in
            guard let value = option["value"], value.stringValue != nil || value.doubleValue != nil else { return nil }
            let label = option["label"].map { JS.toString($0) } ?? JS.toString(value)
            let symbol = variant == .screen ? option["systemImage"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 } : nil
            return Option(label: label, value: value, systemImage: symbol)
        }
    }

    /// One option: its label, with its symbol before it; a segment shows the symbol alone.
    private struct OptionLabel: View {
        let option: Option
        let segmented: Bool

        var body: some View {
            if let symbol = option.systemImage {
                if segmented {
                    SymbolImage(name: symbol).accessibilityLabel(option.label)
                } else {
                    Label {
                        Text(option.label)
                    } icon: {
                        SymbolImage(name: symbol)
                    }
                }
            } else {
                Text(option.label)
            }
        }
    }
}

private struct PickerStyleModifier: ViewModifier {
    let style: String?

    func body(content: Content) -> some View {
        switch style {
        case "segmented": content.pickerStyle(.segmented).labelsHidden()
        case "inline": content.pickerStyle(.inline)
        #if os(iOS)
        case "wheel": content.pickerStyle(.wheel)
        case "navigationLink": content.pickerStyle(.navigationLink)
        #endif
        case "menu": content.pickerStyle(.menu)
        default: content.pickerStyle(.automatic)
        }
    }
}
