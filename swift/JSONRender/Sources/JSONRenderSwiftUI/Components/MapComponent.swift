import MapKit
import SwiftUI

/// `Map` — `latitude`, `longitude`, `span`, `markers`, `interactive`, `style`, `height`; emits `press`.
/// A SwiftUI MapKit map centred on the coordinate, showing `span` degrees of latitude and longitude
/// (``defaultSpan`` by default), in a box `height` points tall (``defaultHeight`` by default).
///
/// `markers` (`[{ latitude, longitude, title?, systemImage?, tint?, id? }]`, often `{ "$state": "/places" }`)
/// are shown as MapKit markers: the first ``maxMarkers`` with valid coordinates; others are skipped.
/// A marker's `systemImage` is its glyph and `tint` (a colour token) its colour; a unique `id` is its
/// identity on the map (``PinID``), else its position. With `on.press`, a tapped marker runs it with
/// the marker as `$datum` (its fields plus `index`, its position in `markers` when it was tapped). A centre out of range frames the markers instead; with neither the map shows
/// "Map unavailable".
///
/// The map is a still preview unless `interactive` is `true` (pan, zoom, rotate), so it doesn't take
/// a scroll view's drags. It never asks for the location: the user's position is shown only when the
/// host opts in with ``SwiftUI/View/jsonRenderMapShowsUserLocation(_:)`` and the app already has
/// permission.
struct MapComponent: View {
    let context: ComponentContext
    @Environment(\.jsonRenderTheme) private var theme
    @Environment(\.jsonRenderMapShowsUserLocation) private var showsUserLocation

    enum Style: String, CaseIterable {
        case standard, hybrid, imagery
    }

    nonisolated static let contract = ComponentContract(
        props: [
            "latitude": [], "longitude": [], "span": [], "markers": [], "interactive": [], "style": Style.names, "height": [],
        ],
        events: ["press"]
    )

    /// The most markers shown.
    static let maxMarkers = 100
    /// Degrees of latitude and longitude shown without `span`.
    static let defaultSpan: Double = 0.05
    /// The spans a map takes; `span` is clamped to them.
    static let spanRange: ClosedRange<Double> = 0.0005...180
    /// The height of a map without `height`, in points.
    static let defaultHeight: Double = 220
    /// The heights a map takes; `height` is clamped to them.
    static let heightRange: ClosedRange<Double> = 80...2_000

    /// A marker's identity on the map: its `id` (a string or number) when it has a unique one, so a
    /// marker keeps its annotation (and its selection) when the array is reordered or items are
    /// inserted before it; otherwise its position in `markers`.
    enum PinID: Hashable {
        case id(JSONValue)
        case position(Int)
    }

    /// One marker to show.
    struct Pin: Equatable {
        let id: PinID
        /// Its position in `markers` (also `$datum.index`).
        let index: Int
        let coordinate: Coordinate
        let title: String
        let systemImage: String?
        let tint: ColorToken?
        /// The marker as the spec gave it, with its `index`: the `$datum` of a press.
        let datum: JSONValue
    }

    /// A coordinate within range (`latitude` -90...90, `longitude` -180...180, both finite).
    struct Coordinate: Equatable {
        let latitude: Double
        let longitude: Double

        init?(latitude: Double?, longitude: Double?) {
            guard let latitude, let longitude, latitude.isFinite, longitude.isFinite,
                  (-90...90).contains(latitude), (-180...180).contains(longitude) else { return nil }
            self.latitude = latitude
            self.longitude = longitude
        }

        var location: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: latitude, longitude: longitude) }
    }

    /// Where the map looks: a region around a valid centre, the markers when the centre is invalid,
    /// or nothing.
    enum Camera: Equatable {
        case region(Coordinate, span: Double)
        case markers
        case none
    }

    var body: some View {
        let props = context.props
        let pins = Self.pins(props.array("markers"))
        let camera = Self.camera(props, pins: pins)
        Group {
            if camera == .none {
                MapUnavailable()
            } else {
                MapCanvas(
                    camera: camera, pins: pins, colors: theme.colors,
                    interactive: props.bool("interactive") == true,
                    style: props.enum("style", as: Style.self) ?? .standard,
                    showsUserLocation: showsUserLocation,
                    pressable: context.element.on["press"] != nil
                ) { pin in context.emit("press", datum: pin.datum) }
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: Self.height(props.double("height")))
    }

    /// `height` clamped to ``heightRange``, or ``defaultHeight``.
    static func height(_ value: Double?) -> Double {
        guard let value, value.isFinite else { return defaultHeight }
        return min(max(value, heightRange.lowerBound), heightRange.upperBound)
    }

    /// Where the map looks for `props`.
    static func camera(_ props: Props, pins: [Pin]) -> Camera {
        if let center = Coordinate(latitude: props.double("latitude"), longitude: props.double("longitude")) {
            let span = props.double("span").flatMap { $0.isFinite ? $0 : nil } ?? defaultSpan
            return .region(center, span: min(max(span, spanRange.lowerBound), spanRange.upperBound))
        }
        return pins.isEmpty ? .none : .markers
    }

    /// The markers to show: objects with valid coordinates, the first ``maxMarkers`` of them.
    static func pins(_ markers: [JSONValue]?) -> [Pin] {
        var pins: [Pin] = []
        var ids: Set<JSONValue> = []
        for (index, marker) in (markers ?? []).enumerated() {
            guard pins.count < maxMarkers else { break }
            guard case .object(var fields) = marker,
                  let coordinate = Coordinate(latitude: fields["latitude"]?.doubleValue, longitude: fields["longitude"]?.doubleValue)
            else { continue }
            let title = fields["title"].map { JS.toString($0) } ?? ""
            let symbol = fields["systemImage"]?.stringValue.flatMap { SymbolImage.exists($0) ? $0 : nil }
            let tint = fields["tint"]?.stringValue.flatMap(ColorToken.init(rawValue:))
            fields["index"] = .number(Double(index))
            var id = PinID.position(index)
            if let value = fields["id"], value.stringValue != nil || value.doubleValue != nil, ids.insert(value).inserted {
                id = .id(value)
            }
            pins.append(Pin(
                id: id, index: index, coordinate: coordinate, title: String(title.prefix(200)), systemImage: symbol, tint: tint,
                datum: .object(fields)
            ))
        }
        return pins
    }
}

/// The MapKit map. Its camera follows the spec: a changed centre or span moves it back.
private struct MapCanvas: View {
    let camera: MapComponent.Camera
    let pins: [MapComponent.Pin]
    let colors: TokenValues<ColorToken, Color>
    let interactive: Bool
    let style: MapComponent.Style
    let showsUserLocation: Bool
    let pressable: Bool
    let press: (MapComponent.Pin) -> Void

    @State private var position: MapCameraPosition = .automatic
    @State private var selection: MapComponent.PinID?

    var body: some View {
        Map(position: $position, interactionModes: interactive ? .all : [], selection: pressable ? $selection : .constant(nil)) {
            ForEach(pins, id: \.id) { pin in
                marker(pin).tag(pin.id)
            }
            if showsUserLocation {
                UserAnnotation()
            }
        }
        .mapStyle(mapStyle)
        .onAppear { position = Self.position(for: camera) }
        .onChange(of: camera) { _, camera in position = Self.position(for: camera) }
        .onChange(of: selection) { _, id in
            guard let id else { return }
            selection = nil
            if let pin = pins.first(where: { $0.id == id }) { press(pin) }
        }
    }

    @MapContentBuilder
    private func marker(_ pin: MapComponent.Pin) -> some MapContent {
        let tint = pin.tint.map { colors[$0] } ?? colors[.accent]
        if let symbol = pin.systemImage {
            Marker(pin.title, systemImage: symbol, coordinate: pin.coordinate.location).tint(tint)
        } else {
            Marker(pin.title, coordinate: pin.coordinate.location).tint(tint)
        }
    }

    private var mapStyle: MapStyle {
        switch style {
        case .standard: .standard
        case .hybrid: .hybrid
        case .imagery: .imagery
        }
    }

    static func position(for camera: MapComponent.Camera) -> MapCameraPosition {
        switch camera {
        case .region(let center, let span):
            .region(MKCoordinateRegion(center: center.location, span: MKCoordinateSpan(latitudeDelta: span, longitudeDelta: span)))
        case .markers, .none:
            .automatic
        }
    }
}

/// A map with nothing to show.
private struct MapUnavailable: View {
    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: "map").font(.title2).accessibilityHidden(true)
            Text("Map unavailable").font(.footnote)
        }
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.quaternary.opacity(0.5))
        .accessibilityElement(children: .combine)
    }
}

extension EnvironmentValues {
    /// Whether `Map` elements show the user's location (off by default). See
    /// ``SwiftUI/View/jsonRenderMapShowsUserLocation(_:)``.
    @Entry public var jsonRenderMapShowsUserLocation = false
}

extension View {
    /// Shows the user's location on `Map` elements. The library never asks for location permission:
    /// the position shows only when your app already has it. Off by default.
    public func jsonRenderMapShowsUserLocation(_ shows: Bool = true) -> some View {
        environment(\.jsonRenderMapShowsUserLocation, shows)
    }
}
