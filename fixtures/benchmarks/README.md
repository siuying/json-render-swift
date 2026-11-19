# Benchmark fixtures

`alternating-stacks.json`: 40 levels of `HStack` / `VStack` alternating, each level holding a `Text`
beside the next level. SwiftUI's layout time for this shape grows exponentially with depth, so it
was the worst case measured for `RenderLimits`; the default `maxDepth` (16) is a traversal ceiling, not chosen from it. `LayoutDepthBenchmark` (Swift tests) renders it
cut at increasing `maxDepth` with both registries; run it with `JSONRENDER_BENCHMARK=1`
(`TEST_RUNNER_JSONRENDER_BENCHMARK=1` for `xcodebuild test`).
