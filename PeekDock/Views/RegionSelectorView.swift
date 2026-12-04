import SwiftUI
import AppKit

/// Full-window overlay showing a Zoom screenshot. The user adjusts a crop region:
/// drag outside the selection to draw a new one, drag inside to move it, drag a corner to resize.
struct RegionSelectorView: View {
    let snapshot: NSImage
    let onConfirm: (CGRect) -> Void  // normalized rect (0–1), top-left origin, relative to the snapshot
    let onCancel: () -> Void
    @Environment(LocalizationManager.self) private var l10n

    /// Current selection in view coordinates (top-left origin).
    @State private var selection: CGRect?
    @State private var dragMode: DragMode?

    private enum DragMode {
        case move(startOrigin: CGPoint)
        case resize(RegionGeometry.Corner)
        case draw(previous: CGRect?)
    }

    private static let handleHitRadius: CGFloat = 15

    var body: some View {
        GeometryReader { geo in
            ZStack {
                // Zoom screenshot as background
                Image(nsImage: snapshot)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                // Dim everything outside selection
                if let rect = selection {
                    Rectangle()
                        .fill(.black.opacity(0.5))
                        .reverseMask {
                            Rectangle()
                                .frame(width: rect.width, height: rect.height)
                                .position(x: rect.midX, y: rect.midY)
                        }

                    // Selection border
                    Rectangle()
                        .strokeBorder(Color.accentColor, lineWidth: 2)
                        .frame(width: rect.width, height: rect.height)
                        .position(x: rect.midX, y: rect.midY)

                    resizeHandles(for: rect)
                }

                // Instructions
                VStack {
                    Text(selection == nil
                         ? l10n.t("region.instructions.initial")
                         : l10n.t("region.instructions.draw"))
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .background(.black.opacity(0.7))
                        .clipShape(Capsule())
                        .padding(.top, 20)
                        .padding(.horizontal, 16)
                    Spacer()
                }
                .allowsHitTesting(false)

                // Confirm / Cancel buttons (always visible)
                VStack {
                    Spacer()
                    HStack(spacing: 16) {
                        Button(l10n.t("region.cancel")) { onCancel() }
                        Button(l10n.t("region.confirm")) { confirmSelection(in: geo.size) }
                            .buttonStyle(.borderedProminent)
                            .disabled(selection == nil)
                    }
                    .padding(.bottom, 24)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in handleDragChanged(value, in: geo.size) }
                    .onEnded { _ in dragMode = nil }
            )
            // Listen for Enter key from KeyWindow
            .onReceive(NotificationCenter.default.publisher(for: .regionSelectorConfirm)) { _ in
                confirmSelection(in: geo.size)
            }
            .onAppear {
                if selection == nil { selection = defaultSelection(in: geo.size) }
            }
            .onChange(of: geo.size) { oldSize, newSize in
                // Keep the selection on the same part of the image if the view is resized.
                if let rect = selection,
                   let normalized = RegionGeometry.normalized(rect, in: imageFrame(in: oldSize)) {
                    selection = RegionGeometry.denormalized(normalized, in: imageFrame(in: newSize))
                } else {
                    selection = defaultSelection(in: newSize)
                }
            }
        }
    }

    private func resizeHandles(for rect: CGRect) -> some View {
        ZStack {
            ForEach(RegionGeometry.Corner.allCases, id: \.self) { corner in
                Circle()
                    .fill(Color.accentColor)
                    .frame(width: 12, height: 12)
                    .position(Self.point(of: corner, in: rect))
            }
        }
    }

    // MARK: - Dragging

    private func handleDragChanged(_ value: DragGesture.Value, in viewSize: CGSize) {
        let bounds = imageFrame(in: viewSize)
        guard !bounds.isEmpty else { return }

        if dragMode == nil {
            dragMode = beginDrag(at: value.startLocation)
        }

        switch dragMode {
        case .move(let startOrigin):
            guard let rect = selection else { return }
            let origin = CGPoint(x: startOrigin.x + value.translation.width,
                                 y: startOrigin.y + value.translation.height)
            selection = RegionGeometry.moved(rect, to: origin, within: bounds)
        case .resize(let corner):
            guard let rect = selection else { return }
            selection = RegionGeometry.resized(rect, corner: corner, to: value.location, within: bounds)
        case .draw(let previous):
            let drawn = RegionGeometry.rect(from: value.startLocation, to: value.location, within: bounds)
            // Until the new rectangle is big enough, keep showing the previous selection so
            // that a plain click outside the selection doesn't discard it.
            if drawn.width >= RegionGeometry.minSize && drawn.height >= RegionGeometry.minSize {
                selection = drawn
            } else {
                selection = previous
            }
        case nil:
            break
        }
    }

    private func beginDrag(at location: CGPoint) -> DragMode {
        guard let rect = selection else { return .draw(previous: nil) }
        // Corner handles take priority (they extend slightly outside the rect).
        let nearest = RegionGeometry.Corner.allCases
            .map { ($0, Self.distance(location, Self.point(of: $0, in: rect))) }
            .min { $0.1 < $1.1 }
        if let (corner, dist) = nearest, dist < Self.handleHitRadius {
            return .resize(corner)
        }
        if rect.contains(location) {
            return .move(startOrigin: rect.origin)
        }
        return .draw(previous: rect)
    }

    // MARK: - Geometry

    private func imageFrame(in viewSize: CGSize) -> CGRect {
        RegionGeometry.renderedImageFrame(imageSize: snapshot.size, in: viewSize)
    }

    private func defaultSelection(in viewSize: CGSize) -> CGRect? {
        RegionGeometry.defaultSelection(in: imageFrame(in: viewSize))
    }

    private static func point(of corner: RegionGeometry.Corner, in rect: CGRect) -> CGPoint {
        switch corner {
        case .topLeft: return CGPoint(x: rect.minX, y: rect.minY)
        case .topRight: return CGPoint(x: rect.maxX, y: rect.minY)
        case .bottomLeft: return CGPoint(x: rect.minX, y: rect.maxY)
        case .bottomRight: return CGPoint(x: rect.maxX, y: rect.maxY)
        }
    }

    private static func distance(_ p1: CGPoint, _ p2: CGPoint) -> CGFloat {
        hypot(p1.x - p2.x, p1.y - p2.y)
    }

    private func confirmSelection(in viewSize: CGSize) {
        guard let rect = selection,
              let normalized = RegionGeometry.normalized(rect, in: imageFrame(in: viewSize)) else { return }
        onConfirm(normalized)
    }
}

// MARK: - Reverse mask helper

extension View {
    func reverseMask<Mask: View>(@ViewBuilder _ mask: () -> Mask) -> some View {
        self.mask(
            Rectangle()
                .overlay(
                    mask()
                        .blendMode(.destinationOut)
                )
        )
    }
}
