import KeyboardKit
import SwiftUI

struct StageKnob: View {
    @Environment(\.studioTheme) private var theme
    let knob: KnobDescriptor
    let number: Int
    let diameter: CGFloat
    let selected: Bool
    let onKnob: ((String) -> Void)?

    var body: some View {
        Button { onKnob?(knob.id) } label: {
            Circle()
                .fill(RadialGradient(colors: theme.chassis, center: .topLeading, startRadius: 0, endRadius: diameter))
                .overlay {
                    Circle().strokeBorder(selected ? theme.pink : theme.muted.opacity(0.6),
                                          lineWidth: selected ? 2 : 1)
                }
                .overlay(alignment: .top) {
                    Capsule().fill(selected ? theme.pink : theme.accentText)
                        .frame(width: min(3, diameter * 0.09), height: diameter * 0.18)
                        .padding(.top, diameter * 0.13)
                }
                .overlay {
                    ViewThatFits(in: .horizontal) {
                        if let name = knob.name { Text(name).fixedSize() }
                        Text("\(number)")
                    }
                    .font(.system(size: min(11, diameter * 0.26), weight: .bold))
                    .foregroundStyle(selected ? theme.emphasisText : theme.text)
                    .frame(width: diameter * 0.82)
                    .offset(y: diameter * 0.1)
                }
                .frame(width: diameter, height: diameter)
                .contentShape(Circle())
                .shadow(color: selected ? theme.pink.opacity(0.55) : .black.opacity(0.35), radius: 3, y: 2)
        }
        .buttonStyle(.plain)
        .disabled(onKnob == nil)
        .accessibilityLabel(knob.name ?? "旋钮")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(knob.name ?? "旋钮 \(number)")
    }
}

extension EnvironmentValues {
    @Entry var stageAnimationEnabled = true
}

// Observe the player here so a new frame refreshes just the display.
struct StageDisplay: View {
    @Environment(\.studioTheme) private var theme
    @Environment(\.stageAnimationEnabled) private var animationEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let spec: DisplaySpec?
    let player: OledPreviewPlayer?
    let preset: OledPresetDescriptor?
    let slotLabel: String?
    let selected: Bool

    var body: some View {
        GeometryReader { geometry in
            let short = min(geometry.size.width, geometry.size.height)
            let bezel = RoundedRectangle(cornerRadius: min(8, short * 0.14))
            ZStack {
                Color.black
                if let spec, spec.kind == .dotMatrix {
                    MatrixLEDPanel(spec: spec, rgba: matrixPixels(for: spec))
                        .padding(short * 0.065)
                } else {
                    bitmap
                        .grayscale(spec?.pixelFormat == .mono1Bit ? 1 : 0)
                        .contrast(spec?.pixelFormat == .mono1Bit ? 2 : 1)
                    if spec?.pixelFormat != .mono1Bit {
                        LinearGradient(stops: [
                            .init(color: .white.opacity(0.17), location: 0),
                            .init(color: .white.opacity(0.04), location: 0.35),
                            .init(color: .clear, location: 0.36)
                        ], startPoint: .topLeading, endPoint: .bottomTrailing)
                    }
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if let slotLabel, spec?.kind != .dotMatrix, short >= 25 {
                    Text(slotLabel).font(.system(size: 7, weight: .bold, design: .monospaced))
                        .foregroundStyle(.white).lineLimit(1)
                        .padding(3).background(.black.opacity(0.65), in: .rect(cornerRadius: 3)).padding(3)
                }
            }
            .clipShape(bezel)
            .overlay { bezel.strokeBorder(selected ? theme.pink : theme.line, lineWidth: 1.5) }
        }
    }

    @ViewBuilder private var bitmap: some View {
        if let preset {
            NativePresetArtwork(preset: preset, large: true, animating: animationEnabled && !reduceMotion)
        } else if let image = player?.image {
            Image(decorative: image, scale: 1).resizable()
                .interpolation(spec?.pixelFormat == .mono1Bit ? .none : .high)
                .scaledToFit()
        } else {
            Image(systemName: "display").resizable().scaledToFit().padding(6)
                .foregroundStyle(.white.opacity(0.45))
        }
    }

    private func matrixPixels(for spec: DisplaySpec) -> [UInt8]? {
        if let frame = player?.matrixFrame { return frame.rgba }
        // OledRenderCoordinator renders contiguous, row-major RGBA previews.
        guard let image = player?.image, image.width == spec.width, image.height == spec.height,
              image.bitsPerPixel == 32, image.bytesPerRow == spec.width * 4,
              let data = image.dataProvider?.data else { return nil }
        return Array(data as Data)
    }
}

/// Drawing and painting use the very same square cells, including the blank
/// margins when the physical screen cutout has a different aspect ratio.
struct MatrixGrid {
    struct Cell: Equatable {
        let x: Int
        let y: Int

        // Include cells between coalesced pointer events, skipping the one
        // already painted during the previous event.
        func stroke(from previous: Cell?, paint: (Int, Int) -> Void) {
            guard let previous else { paint(x, y); return }
            let dx = x - previous.x, dy = y - previous.y
            let steps = max(abs(dx), abs(dy))
            guard steps > 0 else { return }
            for i in 1...steps {
                let fraction = Double(i) / Double(steps)
                paint(previous.x + Int((Double(dx) * fraction).rounded()),
                      previous.y + Int((Double(dy) * fraction).rounded()))
            }
        }
    }

    let pitch: CGFloat
    private let frame: CGRect

    init(spec: DisplaySpec, size: CGSize) {
        let columns = CGFloat(spec.width), rows = CGFloat(spec.height)
        pitch = min(size.width / columns, size.height / rows)
        let width = pitch * columns, height = pitch * rows
        frame = CGRect(x: (size.width - width) / 2, y: (size.height - height) / 2,
                       width: width, height: height)
    }

    func center(x: Int, y: Int) -> CGPoint {
        CGPoint(x: frame.minX + (CGFloat(x) + 0.5) * pitch, y: frame.minY + (CGFloat(y) + 0.5) * pitch)
    }

    func cell(at point: CGPoint) -> Cell? {
        guard pitch > 0, frame.contains(point) else { return nil }
        return Cell(x: Int((point.x - frame.minX) / pitch), y: Int((point.y - frame.minY) / pitch))
    }
}

struct MatrixLEDPanel: View {
    @Environment(\.studioTheme) private var theme
    let spec: DisplaySpec
    let rgba: [UInt8]?

    private var pixels: [UInt8]? {
        guard let rgba else { return nil }
        return try? DisplayQuantizer.pixels(rgba, width: spec.width, height: spec.height, format: spec.pixelFormat)
    }

    var body: some View {
        Canvas { context, size in
            let columns = spec.width, rows = spec.height
            guard columns > 0, rows > 0, columns <= Int.max / rows / 4 else { return }
            let grid = MatrixGrid(spec: spec, size: size)
            let pitch = grid.pitch
            let pixels = self.pixels
            let dark = theme.isDark
            let diameter = pitch * (dark ? 0.7 : 0.78)
            let off = dark ? Color(white: 0.13) : theme.pink.opacity(0.22)
            for y in 0..<rows {
                for x in 0..<columns {
                    let center = grid.center(x: x, y: y)
                    let rect = CGRect(x: center.x - diameter / 2, y: center.y - diameter / 2,
                                      width: diameter, height: diameter)
                    let led = Path(roundedRect: rect, cornerRadius: diameter * (dark ? 0.26 : 0.42))
                    let i = (y * columns + x) * 4
                    guard let pixels, pixels[i + 3] > 0, max(pixels[i], pixels[i + 1], pixels[i + 2]) > 0 else {
                        context.fill(led, with: .color(off))
                        continue
                    }
                    let color = Color(rgb: RGB(pixels[i], pixels[i + 1], pixels[i + 2]))
                    let halo = Path(ellipseIn: rect.insetBy(dx: -pitch * 0.42, dy: -pitch * 0.42))
                    context.fill(halo, with: .radialGradient(Gradient(colors: [color.opacity(dark ? 0.8 : 0.55), .clear]),
                                                              center: center, startRadius: 0, endRadius: pitch * 0.78))
                    context.fill(led, with: .color(color))
                    if !dark {
                        context.fill(led, with: .linearGradient(Gradient(colors: [.white.opacity(0.42), .clear]),
                                                                startPoint: CGPoint(x: rect.midX, y: rect.minY),
                                                                endPoint: center))
                    }
                }
            }
        }
        .background(.black)
    }
}
