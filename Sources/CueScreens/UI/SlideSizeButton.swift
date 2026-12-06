import SwiftUI

/// The presentation's own slide size, from the editor's header. The label shows the size; the popover sets
/// another one and says what happens to what is already on the slides.
struct SlideSizeButton: View {
    @Binding var presentation: Presentation
    @State private var open = false
    @State private var width = SlideSize.standard.w
    @State private var height = SlideSize.standard.h
    /// On: what is placed on the slides keeps its share of the slide. Off: it keeps its place in points.
    @State private var scaleContents = true

    /// Common shapes, with the name each one goes by.
    private struct Preset: Identifiable {
        let w: Double, h: Double, name: String
        var id: String { "\(w)x\(h)" }
    }
    private static let presets = [
        Preset(w: 1920, h: 1080, name: "16:9"),
        Preset(w: 3840, h: 1080, name: "32:9"),
        Preset(w: 2160, h: 1080, name: "2:1"),
        Preset(w: 1080, h: 1920, name: "Vertical"),
        Preset(w: 1440, h: 1080, name: "4:3"),
        Preset(w: 1080, h: 1080, name: "Square"),
    ]

    var body: some View {
        Button(Self.label(presentation.size)) {
            width = presentation.size.w
            height = presentation.size.h
            open.toggle()
        }
        .help("The slide size of this presentation. Change it for slides of another shape, such as a wide or vertical screen.")
        .popover(isPresented: $open, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 14) {
                Text("Slide size").font(Signal.sans(12, .bold))
                HStack(spacing: 8) {
                    sizeField("Width", value: $width)
                    Text("×").font(Signal.sans(12)).foregroundStyle(Signal.inkMuted).padding(.top, 14)
                    sizeField("Height", value: $height)
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text("Presets").font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle)
                    presetRow(Array(Self.presets.prefix(3)))
                    presetRow(Array(Self.presets.dropFirst(3)))
                }
                Toggle("Scale what is on the slides", isOn: $scaleContents)
                    .toggleStyle(.checkbox).font(Signal.sans(12))
                    .help("On: boxes and text sizes on the slides grow or shrink with the new size, so the layout keeps its proportions. Off: everything keeps its place in points from the top left, and what falls outside the slide is cut off.")
                Text("Only this presentation's slides change. Themes, props, messages and stage layouts stay \(Self.label(.standard)).")
                    .font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle).fixedSize(horizontal: false, vertical: true)
                HStack {
                    if !presentation.size.isStandard {
                        Button("Back to \(Self.label(.standard))") {
                            presentation.resize(to: nil, scalingContents: scaleContents)
                            open = false
                        }
                        .help("Return this presentation's slides to the standard size")
                    }
                    Spacer()
                    Button("Apply") {
                        presentation.resize(to: SlideSize(w: width, h: height), scalingContents: scaleContents)
                        open = false
                    }
                    .keyboardShortcut(.defaultAction)
                    .help("Give this presentation's slides the size in the fields")
                }
            }
            .padding(14).frame(width: 360)
        }
    }

    private static func label(_ s: SlideSize) -> String { "\(Int(s.w)) × \(Int(s.h))" }

    private func sizeField(_ title: String, value: Binding<Double>) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle)
            TextField("", value: value, format: .number).frame(width: 90)
        }
    }

    private func presetRow(_ row: [Preset]) -> some View {
        HStack(spacing: 6) {
            ForEach(row) { p in
                Button {
                    width = p.w
                    height = p.h
                } label: {
                    VStack(spacing: 1) {
                        Text(Self.label(SlideSize(w: p.w, h: p.h))).font(Signal.sans(11))
                        Text(p.name).font(Signal.sans(10)).foregroundStyle(Signal.inkSubtle)
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
        }
    }
}
