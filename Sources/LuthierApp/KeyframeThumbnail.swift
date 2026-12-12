import AppKit
import KeyboardKit
import LightingEngine
import SwiftUI

enum FillScope: String, CaseIterable {
    case row = "整行", group = "区域", all = "全键盘"

    func includes(_ candidate: KeyDescriptor, from source: KeyDescriptor) -> Bool {
        switch self {
        case .row: abs(candidate.y - source.y) < 0.01
        case .group: source.group.map { candidate.group == $0 } ?? (candidate.id == source.id)
        case .all: true
        }
    }
}

enum FramePattern {
    // Pair opposite rows by nearest key centre. Unpaired keys retain their color,
    // so mirroring twice also restores staggered and unequal rows.
    static func mirror(_ colors: [String: RGB], layout: KeyboardLayout, horizontal: Bool) -> [String: RGB] {
        let rows = Dictionary(grouping: layout.keys, by: \.y).sorted { $0.key < $1.key }
            .map { $0.value.sorted { $0.x < $1.x } }
        var result = colors
        func swapColors(_ a: KeyDescriptor, _ b: KeyDescriptor) {
            result[a.id] = colors[b.id]
            result[b.id] = colors[a.id]
        }
        if horizontal {
            for row in rows {
                for (a, b) in zip(row.prefix(row.count / 2), row.reversed()) { swapColors(a, b) }
            }
        } else {
            func distance(_ a: KeyDescriptor, _ b: KeyDescriptor) -> Double {
                abs(a.x + a.w / 2 - b.x - b.w / 2)
            }
            for (top, bottom) in zip(rows.prefix(rows.count / 2), rows.reversed()) {
                var free = bottom
                for key in top {
                    guard let i = free.indices.min(by: { distance(key, free[$0]) < distance(key, free[$1]) }) else { break }
                    swapColors(key, free.remove(at: i))
                }
            }
        }
        return result
    }

    static func transition(from first: Keyframe, to next: Keyframe) -> Keyframe {
        let pair = KeyframeClip(name: "", templateID: "", frames: [first, next], interpolate: true)
        let keys = Set(first.colors.keys).union(next.colors.keys)
        return Keyframe(holdMs: first.holdMs, colors: pair.sample(at: Double(first.durationMs) / 2, keys: Array(keys)))
    }
}

struct KeyframeThumbnail: View, Equatable {
    @Environment(\.studioTheme) private var theme

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.layout == rhs.layout && lhs.colors == rhs.colors
    }

    let layout: KeyboardLayout
    let colors: [String: RGB]

    var body: some View {
        Canvas { context, size in
            let projection = KeyboardProjection(bounds: layout.boundingBox, fitting: size)
            let gap = min(0.4, projection.unit * 0.08)
            for key in layout.keys {
                let placement = projection.place(key)
                var cap = context
                cap.concatenate(placement.transform)
                let rect = placement.rect.insetBy(dx: gap, dy: gap)
                let rgb = colors[key.id] ?? RGB(0, 0, 0)
                let color = rgb == RGB(0, 0, 0) ? theme.keyFace(special: false)[0] : Color(rgb: rgb)
                cap.fill(Path(roundedRect: rect, cornerRadius: gap * 2), with: .color(color))
            }
            if let screen = layout.oledRect {
                context.fill(Path(roundedRect: projection.rect(screen).insetBy(dx: gap, dy: gap), cornerRadius: gap),
                             with: .color(.black))
            }
            for knob in layout.resolvedKnobs {
                if let rect = knob.rect {
                    context.fill(Path(ellipseIn: projection.rect(rect).insetBy(dx: gap, dy: gap)), with: .color(theme.muted))
                }
            }
        }
        .frame(width: 104, height: 40)
        .background(theme.plate, in: .rect(cornerRadius: 5))
    }
}

struct FrameDurationButton: View {
    @Environment(\.studioTheme) private var theme
    let frame: Keyframe
    let maxFPS: Int?
    let apply: (Int, Bool) -> Void
    @State private var presented = false
    @State private var input = ""
    @State private var all = false

    var body: some View {
        StudioChip(title: "\(frame.holdMs) ms", compact: true) {
            input = String(frame.holdMs)
            all = false
            presented = true
        }
        .accessibilityLabel("帧停留时长 \(frame.holdMs) 毫秒")
        .popover(isPresented: $presented) {
            VStack(alignment: .leading, spacing: 12) {
                StudioSectionTitle(title: "帧停留时长", icon: "timer")
                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 4)) {
                    ForEach([50, 100, 120, 200, 300, 500, 1000], id: \.self) { value in
                        StudioChip(title: String(value), selected: Int(input) == value) { input = String(value) }
                    }
                }
                HStack {
                    TextField("10–10000", text: $input).textFieldStyle(ThemedTextFieldStyle())
                    Text("ms").foregroundStyle(theme.muted)
                }
                if let maxFPS, let ms = Int(input) {
                    let interval = Int(ceil(1000 / Double(maxFPS)))
                    if ms < interval {
                        Text("当前连接约每 \(interval) ms 刷新一次，部分帧可能跳过。").font(.caption).foregroundStyle(theme.muted)
                    }
                }
                Toggle("应用到全部帧", isOn: $all)
                    .toggleStyle(.switch).controlSize(.small).tint(theme.accent)
                HStack {
                    Spacer()
                    ThemedPrimaryButton("应用", icon: "checkmark") {
                        if let ms = Int(input) { apply(ms, all) }
                        presented = false
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!(10...10_000).contains(Int(input) ?? 0))
                }
            }
            .frame(width: 260).padding()
            .foregroundStyle(theme.text)
            .background(theme.surface)
        }
    }
}

// Only live preview also monitors child windows. Text editors keep native undo and navigation.
struct WindowKeyMonitor: NSViewRepresentable {
    var includeChildWindows: Bool = false
    let handle: (NSEvent) -> Bool

    final class Host: NSView {
        var includeChildWindows = false
        var handle: ((NSEvent) -> Bool)?
        var monitor: Any?

        private func includes(_ target: NSWindow) -> Bool {
            guard let window else { return false }
            var candidate: NSWindow? = target
            while let current = candidate {
                if current === window { return true }
                candidate = includeChildWindows ? current.parent : nil
            }
            return false
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let target = event.window, target.isKeyWindow, self.includes(target),
                      !KeyEventPolicy.isEditingText(target.firstResponder), self.handle?(event) == true else { return event }
                return nil
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }

    func makeNSView(context: Context) -> Host { Host() }
    func updateNSView(_ view: Host, context: Context) {
        view.includeChildWindows = includeChildWindows
        view.handle = handle
    }
    static func dismantleNSView(_ view: Host, coordinator: ()) { view.stop() }
}
