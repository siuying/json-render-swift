import Foundation
import MapKit
import SwiftUI
import Testing
@testable import JSONRenderSwiftUI
#if os(macOS)
import AppKit
#endif

/// `Map`: which markers show, where the camera looks, sizes, a marker press with `$datum`, and the
/// unavailable state.
@Suite("Map", .serialized)
@MainActor
struct MapTests {
    private func marker(_ latitude: JSONValue, _ longitude: JSONValue, _ extra: [String: JSONValue] = [:]) -> JSONValue {
        .object(["latitude": latitude, "longitude": longitude].merging(extra) { $1 })
    }

    @Test func markersNeedValidCoordinatesAndStopAtTheLimit() {
        let pins = MapComponent.pins([
            marker(51.5, -0.1, ["title": "Harbour", "systemImage": "cup.and.saucer.fill", "tint": "warning", "id": "harbour"]),
            marker(91, 0),
            marker(0, -181),
            marker("51.5", 0),
            marker(.number(.nan), 0),
            "not a marker",
            marker(-33.86, 151.21, ["systemImage": "no.such.symbol", "tint": "#ff0000"]),
        ])
        #expect(pins.map(\.index) == [0, 6], "invalid markers are skipped; indexes are positions in markers")
        #expect(pins[0].title == "Harbour")
        #expect(pins[0].systemImage == "cup.and.saucer.fill")
        #expect(pins[0].tint == .warning)
        #expect(pins[1].systemImage == nil && pins[1].tint == nil, "an unknown symbol or colour falls back")
        #expect(pins[0].datum["id"] == "harbour")
        #expect(pins[0].datum["index"] == 0)
        #expect(pins[1].datum["index"] == 6)

        let many = MapComponent.pins((0..<150).map { marker(.number(Double($0) / 10), 0) })
        #expect(many.count == MapComponent.maxMarkers)
        #expect(MapComponent.pins(nil).isEmpty)
    }

    @Test func aMarkersIdentityIsItsUniqueIDElseItsPosition() {
        let pins = MapComponent.pins([
            marker(1, 1, ["id": "harbour"]),
            marker(2, 2, ["id": 7]),
            marker(3, 3),
            marker(4, 4, ["id": "harbour"]),
            marker(5, 5, ["id": ["nested": true]]),
        ])
        #expect(pins.map(\.id) == [.id("harbour"), .id(7), .position(2), .position(3), .position(4)], "duplicates and non-scalar ids fall back")
        #expect(pins.map(\.index) == [0, 1, 2, 3, 4])

        // Reordered: the same ids, new positions; $datum.index follows the array.
        let reordered = MapComponent.pins([marker(2, 2, ["id": 7]), marker(1, 1, ["id": "harbour"])])
        #expect(reordered.map(\.id) == [.id(7), .id("harbour")])
        #expect(reordered.map { $0.datum["index"] } == [0, 1])
    }

    @Test func theCameraFollowsTheCentreOrFramesTheMarkers() {
        let pins = MapComponent.pins([marker(1, 1)])
        let center = MapComponent.Coordinate(latitude: 51.5, longitude: -0.1)!
        #expect(MapComponent.camera(Props(["latitude": 51.5, "longitude": -0.1]), pins: pins) == .region(center, span: 0.05))
        #expect(MapComponent.camera(Props(["latitude": 51.5, "longitude": -0.1, "span": 1_000]), pins: []) == .region(center, span: 180))
        #expect(MapComponent.camera(Props(["latitude": 51.5, "longitude": -0.1, "span": 0]), pins: []) == .region(center, span: 0.0005))
        #expect(MapComponent.camera(Props(["latitude": 95, "longitude": 0]), pins: pins) == .markers)
        #expect(MapComponent.camera(Props([:]), pins: []) == .none)
    }

    @Test func heightDefaultsAndClamps() {
        #expect(MapComponent.height(nil) == 220)
        #expect(MapComponent.height(10) == 80)
        #expect(MapComponent.height(9_000) == 2_000)
        #expect(MapComponent.height(.infinity) == 220)
    }

    @Test func aMarkerPressRunsWithTheMarkerAsDatum() async throws {
        let session = FormSession(spec: screenSpec([
            "root": ["type": "Map", "props": ["latitude": 51.5, "longitude": -0.1, "markers": ["$state": "/stores"]], "on": ["press": [
                "action": "setState", "params": ["statePath": "/ui/picked", "value": ["$datum": "/id"]],
            ]]],
        ], state: ["stores": [["id": "harbour", "latitude": 51.5, "longitude": -0.1]], "ui": ["picked": ""]]))
        let pins = MapComponent.pins(session.store.value(at: "/stores")?.arrayValue)
        let pin = try #require(pins.first)
        await session.emit("press", from: "root", datum: pin.datum)
        #expect(session.store.value(at: "/ui/picked") == "harbour")
    }

    #if os(macOS)
    private func host(_ props: [String: JSONValue]) -> InteractionHost {
        let session = FormSession(spec: screenSpec([
            "root": ["type": "VStack", "children": ["map"]],
            "map": ["type": "Map", "props": .object(props)],
        ]))
        return InteractionHost(JSONRenderView(session: session).jsonRenderRegistry(.screen))
    }

    @Test func rendersAStillMapAtItsHeight() async throws {
        let host = host(["latitude": 51.5, "longitude": -0.1, "height": 150, "markers": [["latitude": 51.5, "longitude": -0.1, "title": "Harbour"]]])
        defer { host.close() }
        let map = try await host.view(MKMapView.self)
        #expect(abs(map.frame.height - 150) < 1, "\(map.frame)")
        #expect(!map.isScrollEnabled && !map.isZoomEnabled, "not interactive by default")
        #expect(!map.showsUserLocation)
        _ = try await host.wait { map.annotations.isEmpty ? nil : true }
        #expect(map.annotations.compactMap { $0.title ?? nil } == ["Harbour"])
    }

    @Test func interactiveMapsPanAndZoom() async throws {
        let host = host(["latitude": 51.5, "longitude": -0.1, "interactive": true])
        defer { host.close() }
        let map = try await host.view(MKMapView.self)
        _ = try await host.wait { map.isScrollEnabled ? true : nil }
        #expect(map.isZoomEnabled)
    }

    @Test func aMapWithNothingToShowSaysSo() async throws {
        let host = host(["latitude": 200, "longitude": 0])
        defer { host.close() }
        _ = try await host.wait { host.nodes().first { $0.label?.contains("Map unavailable") == true } }
    }
    #endif
}
