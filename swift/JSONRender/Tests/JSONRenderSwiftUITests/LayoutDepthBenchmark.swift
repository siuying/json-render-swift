import Foundation
import Testing
@testable import JSONRenderSwiftUI

/// Measures the first layout of `fixtures/benchmarks/alternating-stacks.json` (the worst-case
/// nesting for SwiftUI layout) cut at increasing ``RenderLimits/maxDepth``, with both registries.
/// Opt-in: set `JSONRENDER_BENCHMARK=1` (`TEST_RUNNER_JSONRENDER_BENCHMARK=1` with xcodebuild).
@Suite("Layout depth benchmark", .serialized, .enabled(if: ProcessInfo.processInfo.environment["JSONRENDER_BENCHMARK"] == "1"))
@MainActor
struct LayoutDepthBenchmark {
    static let depths = (ProcessInfo.processInfo.environment["JSONRENDER_BENCHMARK_DEPTHS"] ?? "8,12,16,20,24,28,32,40").split(separator: ",").compactMap { Int($0) }

    /// How a layout is measured: mounted in a 390×844 window (what a screen does), or asked for
    /// its ideal size with no constraints (`fixedSize`, what a scroll view's content is asked).
    enum Pass: String, CaseIterable {
        case mount, idealSize
    }

    nonisolated static let cases = ["swiftui", "swiftui-screen", "swiftui-screen-framed"].flatMap { catalog in
        Pass.allCases.map { "\(catalog)/\($0.rawValue)" }
    }

    /// The fixture, with a flexible `frame` on every element when `framed`.
    private func fixture(framed: Bool) throws -> Spec {
        let json = try Fixtures.json("benchmarks/alternating-stacks.json")
        guard framed, case .object(var document) = json, case .object(let elements)? = document["elements"] else {
            return Spec(json: json)
        }
        document["elements"] = .object(elements.mapValues { element in
            guard case .object(var members) = element, case .object(var props)? = members["props"] else { return element }
            props["frame"] = ["maxWidth": "fill"]
            members["props"] = .object(props)
            return .object(members)
        })
        return Spec(json: .object(document))
    }

    /// `JSONRENDER_BENCHMARK_FRAMES` overrides ``RenderLimits/maxNestedFrames``.
    static let frames = ProcessInfo.processInfo.environment["JSONRENDER_BENCHMARK_FRAMES"].flatMap { Int($0) }
        ?? RenderLimits.standard.maxNestedFrames

    @Test(arguments: cases)
    func firstLayoutByDepth(_ name: String) throws {
        let parts = name.split(separator: "/").map(String.init)
        let spec = try fixture(framed: parts[0].hasSuffix("framed"))
        let registry: ComponentRegistry = parts[0] == "swiftui" ? .standard : .screen
        let pass = try #require(Pass(rawValue: parts[1]))
        let clock = ContinuousClock()
        var report: [String] = []
        for depth in Self.depths {
            var samples: [Duration] = []
            for _ in 0..<3 {
                let session = FormSession(spec: spec, renderLimits: RenderLimits(maxDepth: depth, maxNestedFrames: Self.frames))
                samples.append(clock.measure {
                    switch pass {
                    case .mount: ScreenHosting.mount(session, registry: registry)
                    case .idealSize: _ = ScreenHosting.fittingSize(session, registry: registry)
                    }
                })
            }
            let median = samples.sorted()[1]
            report.append("\(depth): \(median.formatted(.units(allowed: [.milliseconds], fractionalPart: .show(length: 1))))")
            if median > .seconds(3) { break }
        }
        print("BENCHMARK \(name) (maxNestedFrames \(Self.frames)) by maxDepth — " + report.joined(separator: ", "))
    }
}
