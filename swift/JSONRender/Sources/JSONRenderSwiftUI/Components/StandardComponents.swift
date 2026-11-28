import SwiftUI

extension ComponentRegistry {
    /// Native SwiftUI renderers for every component in the `@json-render/swift` forms catalog
    /// (`swiftui`).
    public static let standard: ComponentRegistry = {
        var registry = ComponentRegistry()
        registry.register("Form", contract: FormComponent.contract) { FormComponent(context: $0) }
        registry.register("Section", contract: SectionComponent.contract) { SectionComponent(context: $0) }
        registry.register("VStack", contract: VStackComponent.formsContract) { VStackComponent(context: $0, variant: .forms) }
        registry.register("HStack", contract: HStackComponent.formsContract) { HStackComponent(context: $0, variant: .forms) }
        registry.register("Text", contract: TextComponent.formsContract) { TextComponent(context: $0, variant: .forms) }
        registry.register("LabeledContent", contract: LabeledContentComponent.contract) { LabeledContentComponent(context: $0) }
        registry.register("Divider", contract: DividerComponent.contract) { _ in DividerComponent() }
        registry.register("TextField", contract: TextFieldComponent.contract) { TextFieldComponent(context: $0) }
        registry.register("SecureField", contract: SecureFieldComponent.contract) { SecureFieldComponent(context: $0) }
        registry.register("Toggle", contract: ToggleComponent.contract) { ToggleComponent(context: $0) }
        registry.register("Picker", contract: PickerComponent.contract) { PickerComponent(context: $0) }
        registry.register("DatePicker", contract: DatePickerComponent.contract) { DatePickerComponent(context: $0) }
        registry.register("Stepper", contract: StepperComponent.contract) { StepperComponent(context: $0) }
        registry.register("Slider", contract: SliderComponent.contract) { SliderComponent(context: $0) }
        registry.register("Button", contract: ButtonComponent.formsContract) { ButtonComponent(context: $0, variant: .forms) }
        registry.register("BarChart", contract: ChartComponent.barContract) { ChartComponent(context: $0, kind: .bar) }
        registry.register("LineChart", contract: ChartComponent.seriesContract) { ChartComponent(context: $0, kind: .line) }
        registry.register("AreaChart", contract: ChartComponent.seriesContract) { ChartComponent(context: $0, kind: .area) }
        registry.register("PieChart", contract: PieChartComponent.contract) { PieChartComponent(context: $0) }
        return registry
    }()
}
