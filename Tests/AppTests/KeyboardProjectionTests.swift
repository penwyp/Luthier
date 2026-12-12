import Foundation
import KeyboardKit
import Testing
@testable import LuthierApp

struct KeyboardProjectionTests {
    @Test func nonSquareMatrixSharesCellCentersAndInterpolatesDrags() {
        let spec = DisplaySpec(width: 5, height: 3, maxFrames: 10, minFrameMs: 20, kind: .dotMatrix)
        let grid = MatrixGrid(spec: spec, size: CGSize(width: 200, height: 200))
        #expect(grid.pitch == 40)
        #expect(grid.cell(at: CGPoint(x: 5, y: 39)) == nil)
        #expect(grid.cell(at: CGPoint(x: 10, y: 161)) == nil)
        for y in 0..<spec.height {
            for x in 0..<spec.width {
                #expect(grid.cell(at: grid.center(x: x, y: y)) == MatrixGrid.Cell(x: x, y: y))
            }
        }
        var stroke = [MatrixGrid.Cell]()
        let start = MatrixGrid.Cell(x: 4, y: 2), end = MatrixGrid.Cell(x: 0, y: 0)
        start.stroke(from: nil) { stroke.append(.init(x: $0, y: $1)) }
        end.stroke(from: start) { stroke.append(.init(x: $0, y: $1)) }
        end.stroke(from: end) { stroke.append(.init(x: $0, y: $1)) }
        #expect(stroke.map(\.x) == [4, 3, 2, 1, 0])
        #expect(stroke.first == start && stroke.last == end)
    }

    @Test func fitsRotatedCornersNegativeOriginKnobsAndScreen() {
        let layout = KeyboardLayout(
            width: 40, height: 24,
            oledRect: .init(x: 4, y: 5, w: 2, h: 1),
            keys: [.init(id: "split", label: "Split", x: 0, y: 1, w: 2, rotation: 45, rx: 0, ry: 1)],
            knobs: [.init(id: "top", rect: .init(x: 4, y: 0, w: 1, h: 1)),
                    .init(id: "right", rect: .init(x: 10, y: 2, w: 1, h: 1))]
        )
        let bounds = layout.boundingBox
        #expect(abs(bounds.x + sqrt(0.5)) < 1e-9)
        #expect(bounds.y == 0 && bounds.h == 6)
        #expect(abs(bounds.x + bounds.w - 11) < 1e-9)

        for size in [CGSize(width: 2200, height: 1600), CGSize(width: 900, height: 200)] {
            let fit = KeyboardProjection(bounds: bounds, fitting: size)
            let frame = fit.rect(bounds)
            #expect(abs(frame.midX - size.width / 2) < 1e-9)
            #expect(abs(frame.midY - size.height / 2) < 1e-9)
            #expect(frame.width <= size.width + 1e-9 && frame.height <= size.height + 1e-9)
            #expect(abs(frame.width - size.width) < 1e-9 || abs(frame.height - size.height) < 1e-9)
            let cap = fit.place(layout.keys[0])
            let rotated = cap.rect.applying(cap.transform)
            #expect(abs(rotated.minX - frame.minX) < 1e-9)
            #expect(abs(rotated.maxY - frame.minY - (1 + 3 * sqrt(0.5)) * fit.unit) < 1e-9)
        }
    }

    @Test func inverseHitTestDisambiguatesOverlappingBoundsAtAnyScale() {
        let layout = KeyboardLayout(width: 8, height: 5, keys: [
            .init(id: "A", label: "A", x: 1, y: 1, rotation: 45, rx: 1, ry: 1),
            .init(id: "B", label: "B", x: 2, y: 1, rotation: 45, rx: 1, ry: 1),
            .init(id: "C", label: "C", x: 5, y: 3, w: 2, rotation: -90)
        ])
        for size in [CGSize(width: 500, height: 300), CGSize(width: 2000, height: 1200)] {
            let fit = KeyboardProjection(bounds: layout.boundingBox, fitting: size)
            let keys = layout.keys.map(fit.place)
            func hits(_ x: Double, _ y: Double) -> [String] {
                let point = fit.rect(.init(x: x, y: y, w: 0, h: 0)).origin
                return keys.filter { $0.contains(point) }.map(\.key.id)
            }
            // Both points lie within both axis-aligned bounding rectangles.
            #expect(hits(1.22, 1.95) == ["A"])
            #expect(hits(1.55, 1.95) == ["B"])
            #expect(hits(1.65, 1.1).isEmpty)
            // Missing rx/ry means rotation around the key's own center.
            #expect(hits(6, 2.75) == ["C"])
            #expect(hits(5.1, 3.2).isEmpty)
        }
    }
}
