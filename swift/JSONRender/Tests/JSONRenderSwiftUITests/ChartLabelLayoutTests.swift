#if os(macOS)
import AppKit
import ImageIO
import SwiftUI
import Testing
import UniformTypeIdentifiers
import Vision
@testable import JSONRenderSwiftUI

@Suite("Chart label layout")
@MainActor
struct ChartLabelLayoutTests {
    private func snapshot(_ host: NSView) throws -> NSBitmapImageRep {
        let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(host.bounds.width * 3),
            pixelsHigh: Int(host.bounds.height * 3), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        bitmap.size = host.bounds.size
        host.cacheDisplay(in: host.bounds, to: bitmap)
        return bitmap
    }

    @Test(arguments: [false, true])
    func cellarValuesAtPhoneWidth(zeroSpend: Bool) async throws {
        func chart(_ kind: ChartComponent.Kind, _ title: String, _ color: String,
                   _ rows: [(String, Double, String)]) throws -> some View {
            let props = Props(["title": .string(title), "height": 200, "color": .string(color),
                "xKey": "x", "yKey": "y", "displayKey": "display", "valueLabelBackground": "#ffffff",
                "data": .array(rows.map { ["x": .string($0.0), "y": .number($0.1), "display": .string($0.2)] })])
            let element = try #require(Element(json: ["type": .string(kind == .bar ? "BarChart" : "LineChart"),
                                                       "props": .object(props.values)]))
            let context = ComponentContext(key: title, element: element, props: props, session: FormSession(), bindings: [:])
            return ChartComponent(context: context, kind: kind).padding(14)
                .background(.white, in: RoundedRectangle(cornerRadius: 14))
        }
        let bottles = try chart(.bar, "Bottles by colour", "#c6431b",
            [("Red", 7, "7"), ("White", 6, "6"), ("Sparkling", 2, "2")])
        let months = [("Jan 2026", 24.5, "£24.50"), ("Feb 2026", zeroSpend ? 0.0 : 16.0, zeroSpend ? "£0.00" : "£16.00"),
                      ("Mar 2026", 38.0, "£38.00"), ("Apr 2026", 22.0, "£22.00"), ("May 2026", 18.5, "£18.50")]
        let spending = try chart(.line, "Spent per month", "#598d9c", months)
        _ = NSApplication.shared
        let host = NSHostingView(rootView: VStack(spacing: 16) { bottles; spending }
            .padding(16).frame(width: 390).background(Color(white: 0.97)).chartEntrance(progress: 1)
            .foregroundStyle(.black).environment(\.colorScheme, .light))
        host.frame.size = host.fittingSize
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(150))
        host.layoutSubtreeIfNeeded()
        let bitmap = try snapshot(host)
        let image = try #require(bitmap.cgImage)
        if let png = bitmap.representation(using: .png, properties: [:]) {
            Attachment.record(png, named: "cellar-charts.png")
        }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        try VNImageRequestHandler(cgImage: image).perform([request])
        let observations = request.results ?? []
        func bounds(of text: String) throws -> CGRect {
            let candidates = observations.compactMap { $0.topCandidates(1).first }
            let label = try #require(candidates.first { $0.string.contains(text) },
                "Missing \(text) among \(candidates.map(\.string))")
            let range = try #require(label.string.range(of: text))
            return try #require(label.boundingBox(for: range)?.boundingBox)
        }
        for (month, _, value) in months {
            let axis = try bounds(of: month)
            let amount = try bounds(of: String(value.dropFirst()))
            #expect(amount.minY > axis.maxY, "The amount must clear the month name")
            #expect(abs(amount.midX - axis.midX) < 0.05, "The amount must align with its month")
        }
    }

    @Test(arguments: [false, true])
    func valueLabelColorsAreOptInAndVisibleOnABar(_ horizontal: Bool) async throws {
        let props = Props(["horizontal": .bool(horizontal), "height": 220, "color": "#123456",
                           "xKey": "x", "yKey": "y", "displayKey": "display",
                           "valueLabelColor": "#00ff00", "valueLabelBackground": "#ff00ff",
                           "data": [["x": "A", "y": 17, "display": "17"]]])
        let element = try #require(Element(json: ["type": "BarChart", "props": .object(props.values)]))
        let context = ComponentContext(key: "chart", element: element, props: props, session: FormSession(), bindings: [:])
        _ = NSApplication.shared
        let host = NSHostingView(rootView: ChartComponent(context: context, kind: .bar)
            .chartEntrance(progress: 1).frame(width: 400, height: 260).background(Color.white))
        host.frame = CGRect(x: 0, y: 0, width: 400, height: 260)
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(150))
        host.layoutSubtreeIfNeeded()
        host.displayIfNeeded()
        let rep = try snapshot(host)
        if let png = rep.representation(using: .png, properties: [:]) {
            try png.write(to: URL(fileURLWithPath: "/tmp/theme-library-label-\(horizontal).png"))
        }
        let image = try #require(rep.cgImage)
        let width = image.width, height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let bitmap = try #require(CGContext(data: &pixels, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        bitmap.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        var foreground = 0, background = 0
        var lastLabelRow = -1, firstBarRow = height
        for i in stride(from: 0, to: pixels.count, by: 4) {
            if pixels[i + 1] > 200 && pixels[i] < 50 && pixels[i + 2] < 50 { foreground += 1 }
            if pixels[i] > 200 && pixels[i + 2] > 200 && pixels[i + 1] < 50 {
                background += 1
                lastLabelRow = i / (width * 4)
            }
            // The blue bar keeps its hue across the gradient. Neutral axes and magenta labels do not.
            if Int(pixels[i + 2]) > Int(pixels[i + 1]) + 12 && Int(pixels[i + 1]) > Int(pixels[i]) + 12 {
                firstBarRow = min(firstBarRow, i / (width * 4))
            }
        }
        if !horizontal {
            #expect(firstBarRow < height && lastLabelRow < firstBarRow, "The maximum value sits above its bar")
        }
        #expect(foreground > 8, "The requested annotation foreground is painted")
        #expect(background > 30, "The requested annotation background separates text from the mark")
    }

    @Test func horizontalLabelsSitInsideTheirBarBands() async throws {
        let props = Props(["title": "Revenue", "horizontal": true, "height": 300, "color": "#ff0000", "xKey": "x", "yKey": "y", "data": [["x": "Alpha", "y": 12], ["x": "Bravo", "y": 8], ["x": "Charlie", "y": 10]]])
        let element = try #require(Element(json: ["type": "BarChart", "props": .object(props.values)]))
        let context = ComponentContext(key: "chart", element: element, props: props, session: FormSession(), bindings: [:])
        _ = NSApplication.shared
        let view = ChartComponent(context: context, kind: .bar).frame(width: 400, height: 340, alignment: .top).background(Color.white).environment(\.colorScheme, .light)
        let host = NSHostingView(rootView: view)
        host.frame = CGRect(x: 0, y: 0, width: 400, height: 340)
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(100))
        host.layoutSubtreeIfNeeded()
        host.displayIfNeeded()
        let representation = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 800, pixelsHigh: 680,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        representation.size = host.bounds.size
        host.cacheDisplay(in: host.bounds, to: representation)
        let image = try #require(representation.cgImage)
        let width = image.width, height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let bitmap = try #require(CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        bitmap.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        var bands: [ClosedRange<Int>] = []
        var start: Int?
        for y in 0..<height {
            let redCount = (0..<width).filter { x in
                let offset = (y * width + x) * 4
                return pixels[offset] > 180 && pixels[offset + 1] < 80 && pixels[offset + 2] < 80
            }.count
            if redCount > 30 { if start == nil { start = y } }
            else if let first = start { bands.append(first...(y - 1)); start = nil }
        }
        #expect(bands.count == 3)
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        try VNImageRequestHandler(cgImage: image).perform([request])
        let url = URL(fileURLWithPath: "/tmp/charts-a-shots/c1-horizontal-hosted.png")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        for (index, label) in ["Alpha", "Bravo", "Charlie"].enumerated() {
            let text = try #require(request.results?.first { $0.topCandidates(1).first?.string.hasPrefix(label) == true })
            let y = Int((1 - text.boundingBox.midY) * Double(height))
            #expect(bands[index].contains(y), "\(label) at y=\(y), bar band \(bands[index])")
        }

    }
}

#endif
