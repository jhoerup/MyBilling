//
//  NodeMapView.swift
//  GridLight Billing App
//
//  Displays GridLight nodes on a map for a given scope (all servers, a single
//  server, or a single customer). Node coordinates are read from the local store
//  (`NodeLocation`), which is populated during the normal data refresh — so the map
//  needs no network access or API keys of its own.
//
//  Rendering uses an MKMapView with our own grid-based decimation rather than
//  SwiftUI's `Map { Marker }` or MapKit's built-in clustering, because a scope can
//  contain many thousands of nodes and those paths do not scale to that volume.
//

import SwiftUI
import SwiftData
import MapKit
import AppKit

/// The set of nodes a map should display.
enum NodeMapScope: Hashable {
    case all
    case server(UUID)
    case customer(serverId: UUID, customerId: Int)
}

/// How nodes are rendered on the map.
enum NodeRenderMode: Hashable {
    /// Grid-decimated markers that aggregate nearby nodes into clickable count clusters.
    case clustered
    /// Every node drawn as a small, non-clickable dot via a single overlay.
    case dots
}

/// A node resolved to a geographic coordinate, ready to plot.
struct MappedNode: Identifiable, Hashable {
    let serverId: UUID
    let serverName: String
    let customerId: Int
    let customerName: String?
    let serial: String
    let name: String?
    let moduleType: ModuleType
    let latitude: Double
    let longitude: Double
    var nodeId: Int? = nil

    var id: String {
        if let nodeId { return "\(serverId.uuidString)-node-\(nodeId)" }
        return "\(serverId.uuidString)-\(customerId)-\(serial)"
    }

    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }

    var title: String {
        if let name, name.isEmpty == false { return name }
        return serial
    }

    var customerLabel: String {
        if let customerName, customerName.isEmpty == false { return customerName }
        return "Customer \(customerId)"
    }

    init(from location: NodeLocation) {
        self.serverId = location.serverId
        self.serverName = location.serverName
        self.customerId = location.customerId
        self.customerName = location.customerName
        self.serial = location.serial
        self.name = location.name
        self.moduleType = ModuleType(rawValue: location.moduleTypeRaw) ?? .unknown
        self.latitude = location.latitude
        self.longitude = location.longitude
        self.nodeId = location.nodeId
    }
}

extension ModuleType {
    /// Distinct color per module family, used for the legend and selected-node card.
    var mapColor: Color {
        switch self {
        case .ampIO: return .orange
        case .amsCPU: return .red
        case .amsCPU_IO: return .pink
        case .gridCPU_LTE: return .purple
        case .gridCPU_LoRa: return .indigo
        case .gridDOT_LTE: return .teal
        case .gridDOT_LoRa: return .green
        case .gridDOT_Radar: return .mint
        case .unknown: return .gray
        }
    }

    /// The AppKit color used for the map markers.
    var nsColor: NSColor {
        switch self {
        case .ampIO: return .systemOrange
        case .amsCPU: return .systemRed
        case .amsCPU_IO: return .systemPink
        case .gridCPU_LTE: return .systemPurple
        case .gridCPU_LoRa: return .systemIndigo
        case .gridDOT_LTE: return .systemTeal
        case .gridDOT_LoRa: return .systemGreen
        case .gridDOT_Radar: return .systemMint
        case .unknown: return .systemGray
        }
    }
}

struct NodeMapView: View {
    let scope: NodeMapScope

    @Query(sort: \NodeLocation.customerId) private var allLocations: [NodeLocation]
    @State private var selectedNode: MappedNode?
    @State private var hiddenTypes: Set<ModuleType> = []
    @State private var renderMode: NodeRenderMode = .clustered

    /// All nodes for the current scope (before the legend type filter).
    private var scopedNodes: [MappedNode] {
        allLocations.compactMap { location in
            switch scope {
            case .all:
                break
            case .server(let id):
                if location.serverId != id { return nil }
            case .customer(let serverId, let customerId):
                if location.serverId != serverId || location.customerId != customerId { return nil }
            }
            return MappedNode(from: location)
        }
    }

    /// The nodes actually plotted: scope nodes minus the types toggled off in the legend.
    private var visibleNodes: [MappedNode] {
        guard hiddenTypes.isEmpty == false else { return scopedNodes }
        return scopedNodes.filter { hiddenTypes.contains($0.moduleType) == false }
    }

    /// Changes whenever the plotted set changes (scope switch, refreshed data, or a legend
    /// toggle), which tells the map view to rebuild its annotations.
    private var signature: String {
        let scopeKey: String
        switch scope {
        case .all: scopeKey = "all"
        case .server(let id): scopeKey = "s-\(id.uuidString)"
        case .customer(let serverId, let customerId): scopeKey = "c-\(serverId.uuidString)-\(customerId)"
        }
        let hiddenKey = ModuleClassifier.displayOrder
            .filter { hiddenTypes.contains($0) }
            .map(\.rawValue)
            .joined(separator: ",")
        let modeKey = renderMode == .dots ? "dots" : "clustered"
        return "\(scopeKey)#\(visibleNodes.count)#\(hiddenKey)#\(modeKey)"
    }

    /// Full per-type counts for the current scope (independent of the type filter), so hidden
    /// types remain listed in the legend and can be toggled back on.
    private var legendCounts: [(type: ModuleType, count: Int)] {
        var counts: [ModuleType: Int] = [:]
        for node in scopedNodes { counts[node.moduleType, default: 0] += 1 }
        return ModuleClassifier.displayOrder.compactMap { type in
            guard let count = counts[type], count > 0 else { return nil }
            return (type: type, count: count)
        }
    }

    var body: some View {
        NodeMapRepresentable(nodes: visibleNodes, signature: signature, renderMode: renderMode, selectedNode: $selectedNode)
            .overlay(alignment: .topLeading) { legendPanel }
            .overlay(alignment: .topTrailing) { renderModePicker }
            .overlay(alignment: .center) { emptyState }
            .overlay(alignment: .bottom) { selectedNodeCard }
    }

    @ViewBuilder
    private var renderModePicker: some View {
        if scopedNodes.isEmpty == false {
            Picker("Render mode", selection: $renderMode) {
                Image(systemName: "circle.grid.3x3.fill").tag(NodeRenderMode.clustered)
                Image(systemName: "circle.dotted").tag(NodeRenderMode.dots)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 96)
            .padding(8)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .padding(12)
            .help("Clustered markers or all nodes as dots")
        }
    }

    // MARK: - Overlays

    @ViewBuilder
    private var legendPanel: some View {
        if legendCounts.isEmpty == false {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text("\(visibleNodes.count) nodes")
                        .font(.subheadline).bold()
                        .monospacedDigit()
                    if hiddenTypes.isEmpty == false {
                        Spacer(minLength: 8)
                        Button("Show all") { hiddenTypes.removeAll() }
                            .font(.caption)
                            .buttonStyle(.plain)
                            .foregroundStyle(.tint)
                    }
                }

                ForEach(legendCounts, id: \.type) { entry in
                    let isHidden = hiddenTypes.contains(entry.type)
                    Button {
                        toggle(entry.type)
                    } label: {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(isHidden ? Color.secondary.opacity(0.25) : entry.type.mapColor)
                                .overlay(Circle().strokeBorder(entry.type.mapColor.opacity(isHidden ? 0.6 : 0), lineWidth: 1))
                                .frame(width: 10, height: 10)
                            Text(entry.type.displayName)
                                .font(.caption)
                                .strikethrough(isHidden, color: .secondary)
                            Spacer(minLength: 8)
                            Text("\(entry.count)")
                                .font(.caption)
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                        .contentShape(Rectangle())
                        .opacity(isHidden ? 0.45 : 1)
                    }
                    .buttonStyle(.plain)
                    .help(isHidden ? "Show \(entry.type.displayName)" : "Hide \(entry.type.displayName)")
                }
            }
            .padding(10)
            .frame(width: 200, alignment: .leading)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .padding(12)
        }
    }

    private func toggle(_ type: ModuleType) {
        if hiddenTypes.contains(type) {
            hiddenTypes.remove(type)
        } else {
            hiddenTypes.insert(type)
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        if scopedNodes.isEmpty {
            VStack(spacing: 6) {
                Image(systemName: "mappin.slash")
                    .font(.largeTitle)
                    .foregroundStyle(.secondary)
                Text("No located nodes for this selection.")
                    .font(.subheadline)
                Text("Refresh to load the latest node locations.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(20)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    @ViewBuilder
    private var selectedNodeCard: some View {
        if let node = selectedNode {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Circle()
                        .fill(node.moduleType.mapColor)
                        .frame(width: 10, height: 10)
                    Text(node.title)
                        .font(.headline)
                    Spacer(minLength: 12)
                    Button {
                        selectedNode = nil
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }

                Text(node.moduleType.displayName)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

                Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 2) {
                    GridRow {
                        Text("Serial").foregroundStyle(.secondary)
                        Text(node.serial).monospacedDigit()
                    }
                    GridRow {
                        Text("Customer").foregroundStyle(.secondary)
                        Text(node.customerLabel)
                    }
                    GridRow {
                        Text("Server").foregroundStyle(.secondary)
                        Text(node.serverName)
                    }
                }
                .font(.caption)
            }
            .padding(12)
            .frame(maxWidth: 320, alignment: .leading)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .padding(16)
        }
    }
}

// MARK: - MKMapView bridge

/// Wraps an `MKMapView` and renders `MappedNode`s. To scale to many thousands of nodes
/// (including dense urban clusters that make MapKit's built-in clustering blow up), the
/// visible nodes are decimated into a coarse grid and only one annotation per grid cell is
/// shown — an individual node when a cell holds one, or a count "cluster" otherwise. The
/// grid is recomputed whenever the visible region changes, so zooming in reveals individual
/// nodes. This keeps the annotation count bounded (~grid size) regardless of the total.
private struct NodeMapRepresentable: NSViewRepresentable {
    let nodes: [MappedNode]
    let signature: String
    let renderMode: NodeRenderMode
    @Binding var selectedNode: MappedNode?

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> MKMapView {
        let mapView = MKMapView()
        mapView.delegate = context.coordinator
        mapView.showsZoomControls = true
        mapView.showsCompass = true
        return mapView
    }

    func updateNSView(_ mapView: MKMapView, context: Context) {
        context.coordinator.parent = self

        if context.coordinator.lastSignature != signature {
            context.coordinator.lastSignature = signature
            context.coordinator.apply(nodes: nodes, mode: renderMode, on: mapView)
        }

        // Reflect a programmatic deselection (e.g. the card's close button).
        if selectedNode == nil, let selected = mapView.selectedAnnotations.first {
            mapView.deselectAnnotation(selected, animated: false)
        }
    }

    final class Coordinator: NSObject, MKMapViewDelegate {
        private static let reuseID = "nodeMarker"
        // Number of grid cells across the visible region; caps the annotation count at cols*rows.
        private static let gridColumns = 42.0
        private static let gridRows = 30.0

        var parent: NodeMapRepresentable
        var lastSignature: String = ""
        private var allNodes: [MappedNode] = []
        private var mode: NodeRenderMode = .clustered

        init(_ parent: NodeMapRepresentable) {
            self.parent = parent
        }

        /// Replaces the full node set and render mode and frames the map to fit it.
        /// In clustered mode the visible grid is recomputed via `regionDidChangeAnimated`;
        /// in dots mode a single overlay draws every node.
        func apply(nodes: [MappedNode], mode: NodeRenderMode, on mapView: MKMapView) {
            allNodes = nodes
            self.mode = mode
            mapView.removeAnnotations(mapView.annotations.filter { !($0 is MKUserLocation) })
            mapView.removeOverlays(mapView.overlays)

            guard nodes.isEmpty == false else { return }

            if let region = boundingRegion(for: nodes) {
                mapView.setRegion(region, animated: false)
            }

            switch mode {
            case .clustered:
                rebuildVisibleAnnotations(on: mapView)
            case .dots:
                mapView.addOverlay(NodeDotsOverlay(nodes: nodes), level: .aboveLabels)
            }
        }

        func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) {
            guard mode == .clustered else { return }
            rebuildVisibleAnnotations(on: mapView)
        }

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            if let dots = overlay as? NodeDotsOverlay {
                return NodeDotsRenderer(overlay: dots)
            }
            return MKOverlayRenderer(overlay: overlay)
        }

        // MARK: Grid decimation

        private func rebuildVisibleAnnotations(on mapView: MKMapView) {
            guard allNodes.isEmpty == false else { return }

            let region = mapView.region
            let latDelta = max(region.span.latitudeDelta, 0.0000001)
            let lonDelta = max(region.span.longitudeDelta, 0.0000001)
            // Include a margin so pins just off-screen are ready when panning.
            let minLat = region.center.latitude - latDelta
            let maxLat = region.center.latitude + latDelta
            let minLon = region.center.longitude - lonDelta
            let maxLon = region.center.longitude + lonDelta
            let cellHeight = (latDelta * 2) / Self.gridRows
            let cellWidth = (lonDelta * 2) / Self.gridColumns

            struct Cell {
                var count = 0
                var sumLat = 0.0
                var sumLon = 0.0
                var moduleCounts: [ModuleType: Int] = [:]
                var representative: MappedNode?
            }

            var cells: [Int: Cell] = [:]
            for node in allNodes {
                guard node.latitude >= minLat, node.latitude <= maxLat,
                      node.longitude >= minLon, node.longitude <= maxLon else { continue }
                let col = Int((node.longitude - minLon) / cellWidth)
                let row = Int((node.latitude - minLat) / cellHeight)
                let key = row * 10_000 + col
                var cell = cells[key] ?? Cell()
                cell.count += 1
                cell.sumLat += node.latitude
                cell.sumLon += node.longitude
                cell.moduleCounts[node.moduleType, default: 0] += 1
                if cell.representative == nil { cell.representative = node }
                cells[key] = cell
            }

            var newAnnotations: [MKAnnotation] = []
            newAnnotations.reserveCapacity(cells.count)
            for cell in cells.values {
                if cell.count == 1, let node = cell.representative {
                    newAnnotations.append(NodePointAnnotation(node: node))
                } else {
                    let center = CLLocationCoordinate2D(
                        latitude: cell.sumLat / Double(cell.count),
                        longitude: cell.sumLon / Double(cell.count)
                    )
                    let dominant = cell.moduleCounts.max(by: { $0.value < $1.value })?.key ?? .unknown
                    newAnnotations.append(NodeClusterAnnotation(coordinate: center, count: cell.count, color: dominant.nsColor))
                }
            }

            let existing = mapView.annotations.filter { !($0 is MKUserLocation) }
            mapView.removeAnnotations(existing)
            mapView.addAnnotations(newAnnotations)
        }

        private func boundingRegion(for nodes: [MappedNode]) -> MKCoordinateRegion? {
            guard let first = nodes.first else { return nil }
            var minLat = first.latitude, maxLat = first.latitude
            var minLon = first.longitude, maxLon = first.longitude
            for node in nodes {
                minLat = min(minLat, node.latitude); maxLat = max(maxLat, node.latitude)
                minLon = min(minLon, node.longitude); maxLon = max(maxLon, node.longitude)
            }
            let center = CLLocationCoordinate2D(latitude: (minLat + maxLat) / 2, longitude: (minLon + maxLon) / 2)
            let span = MKCoordinateSpan(
                latitudeDelta: max((maxLat - minLat) * 1.3, 0.01),
                longitudeDelta: max((maxLon - minLon) * 1.3, 0.01)
            )
            return MKCoordinateRegion(center: center, span: span)
        }

        // MARK: Annotation views & selection

        func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            if annotation is MKUserLocation { return nil }

            let view = (mapView.dequeueReusableAnnotationView(withIdentifier: Self.reuseID) as? MKMarkerAnnotationView)
                ?? MKMarkerAnnotationView(annotation: annotation, reuseIdentifier: Self.reuseID)
            view.annotation = annotation
            view.animatesWhenAdded = false
            view.canShowCallout = false
            view.displayPriority = .required

            if let cluster = annotation as? NodeClusterAnnotation {
                view.markerTintColor = cluster.color
                view.glyphText = cluster.count > 999 ? "999+" : "\(cluster.count)"
            } else if let point = annotation as? NodePointAnnotation {
                view.markerTintColor = point.node.moduleType.nsColor
                view.glyphText = nil
            }
            return view
        }

        func mapView(_ mapView: MKMapView, didSelect view: MKAnnotationView) {
            if let node = (view.annotation as? NodePointAnnotation)?.node {
                parent.selectedNode = node
            } else if let cluster = view.annotation as? NodeClusterAnnotation {
                // Zoom in one step centered on the cluster to break it apart.
                mapView.deselectAnnotation(cluster, animated: false)
                let region = mapView.region
                let zoomed = MKCoordinateRegion(
                    center: cluster.coordinate,
                    span: MKCoordinateSpan(
                        latitudeDelta: region.span.latitudeDelta / 3,
                        longitudeDelta: region.span.longitudeDelta / 3
                    )
                )
                mapView.setRegion(zoomed, animated: true)
            }
        }

        func mapView(_ mapView: MKMapView, didDeselect view: MKAnnotationView) {
            if view.annotation is NodePointAnnotation, parent.selectedNode != nil {
                parent.selectedNode = nil
            }
        }
    }
}

/// A single node plotted on the map.
private final class NodePointAnnotation: NSObject, MKAnnotation {
    let node: MappedNode
    let coordinate: CLLocationCoordinate2D

    var title: String? { node.title }
    var subtitle: String? { node.moduleType.displayName }

    init(node: MappedNode) {
        self.node = node
        self.coordinate = node.coordinate
    }
}

/// A decimated group of nearby nodes, shown as a single count marker.
private final class NodeClusterAnnotation: NSObject, MKAnnotation {
    let coordinate: CLLocationCoordinate2D
    let count: Int
    let color: NSColor

    init(coordinate: CLLocationCoordinate2D, count: Int, color: NSColor) {
        self.coordinate = coordinate
        self.count = count
        self.color = color
    }
}

// MARK: - Dots overlay (non-aggregated, every node)

private struct NodeDot {
    let point: MKMapPoint
    let color: CGColor
}

/// A single overlay covering all nodes, drawn as small dots by `NodeDotsRenderer`.
/// Using one overlay (Core Graphics) instead of thousands of annotations keeps memory and
/// CPU bounded even for tens of thousands of points.
private final class NodeDotsOverlay: NSObject, MKOverlay {
    let dots: [NodeDot]
    let boundingMapRect: MKMapRect

    var coordinate: CLLocationCoordinate2D {
        MKMapPoint(x: boundingMapRect.midX, y: boundingMapRect.midY).coordinate
    }

    init(nodes: [MappedNode]) {
        var dots: [NodeDot] = []
        dots.reserveCapacity(nodes.count)
        var rect = MKMapRect.null
        for node in nodes {
            let mapPoint = MKMapPoint(node.coordinate)
            dots.append(NodeDot(point: mapPoint, color: node.moduleType.nsColor.cgColor))
            rect = rect.union(MKMapRect(origin: mapPoint, size: MKMapSize(width: 0, height: 0)))
        }
        self.dots = dots
        self.boundingMapRect = rect.isNull ? .world : rect
    }
}

private final class NodeDotsRenderer: MKOverlayRenderer {
    override func draw(_ mapRect: MKMapRect, zoomScale: MKZoomScale, in context: CGContext) {
        guard let overlay = overlay as? NodeDotsOverlay else { return }

        // Constant on-screen dot size regardless of zoom.
        let radius = 2.5 / zoomScale
        // Small margin so dots near the tile edge still draw.
        let drawRect = mapRect.insetBy(dx: -radius * 4, dy: -radius * 4)

        for dot in overlay.dots {
            guard drawRect.contains(dot.point) else { continue }
            let p = point(for: dot.point)
            context.setFillColor(dot.color)
            context.fillEllipse(in: CGRect(x: p.x - radius, y: p.y - radius, width: radius * 2, height: radius * 2))
        }
    }
}
