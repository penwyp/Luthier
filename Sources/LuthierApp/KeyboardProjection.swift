import CoreGraphics
import KeyboardKit

/// Stage and thumbnail coordinates, including layouts whose first key starts
/// away from (0, 0) or whose rotated corners extend beyond the declared board.
struct KeyboardProjection {
    let unit: CGFloat
    let size: CGSize
    private let origin: CGPoint

    init(bounds: RectU, fitting available: CGSize, maxUnit: CGFloat = .infinity) {
        let scale = min(maxUnit, available.width / bounds.w, available.height / bounds.h)
        unit = scale.isFinite ? max(0, scale) : 0
        size = CGSize(width: bounds.w * unit, height: bounds.h * unit)
        origin = CGPoint(x: (available.width - size.width) / 2 - bounds.x * unit,
                         y: (available.height - size.height) / 2 - bounds.y * unit)
    }

    func rect(_ source: RectU) -> CGRect {
        CGRect(x: origin.x + source.x * unit, y: origin.y + source.y * unit,
               width: source.w * unit, height: source.h * unit)
    }

    func place(_ key: KeyDescriptor) -> KeyPlacement {
        let rect = rect(key.rect)
        let degrees = (key.rotation ?? 0).truncatingRemainder(dividingBy: 360)
        guard degrees != 0 else { return KeyPlacement(key: key, rect: rect, transform: .identity) }
        let x: CGFloat = key.rx.map { origin.x + CGFloat($0) * unit } ?? rect.midX
        let y: CGFloat = key.ry.map { origin.y + CGFloat($0) * unit } ?? rect.midY
        let rotation = CGAffineTransform(translationX: x, y: y)
            .rotated(by: degrees * .pi / 180)
            .translatedBy(x: -x, y: -y)
        return KeyPlacement(key: key, rect: rect, transform: rotation)
    }
}

struct KeyPlacement {
    let key: KeyDescriptor
    let rect: CGRect
    let transform: CGAffineTransform

    func contains(_ point: CGPoint) -> Bool {
        rect.contains(point.applying(transform.inverted()))
    }
}
