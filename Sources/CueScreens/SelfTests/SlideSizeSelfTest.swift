// Development self-tests: compiled into debug builds only, never into a release.
#if DEBUG
import AppKit
import SwiftUI

/// CUESCREENS_SLIDESIZETEST=<dir> (with CUESCREENS_TOOLTEST, on a throwaway library): a presentation's own
/// slide size. Checks the model, where a sized slide lands, and the pixels both ways it is drawn (the canvas
/// for previews and windows, the whole screen for the video outputs). Writes PNGs to look at and a result dict.
@MainActor
enum SlideSizeSelfTest {
    static func run(_ dir: URL) async -> [String: Any] {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var r: [String: Any] = [:]

        /// The picture as plain RGBA bytes, top row first.
        func pixels(_ cg: CGImage?) -> (w: Int, h: Int, at: (Double, Double) -> (Int, Int, Int, Int))? {
            guard let cg else { return nil }
            let w = cg.width, h = cg.height
            var buf = [UInt8](repeating: 0, count: w * h * 4)
            guard let ctx = CGContext(data: &buf, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            let copy = buf
            // Fractions of the picture, from the top left.
            return (w, h, { fx, fy in
                let x = min(w - 1, max(0, Int(fx * Double(w)))), y = min(h - 1, max(0, Int(fy * Double(h))))
                let o = (y * w + x) * 4
                return (Int(copy[o]), Int(copy[o + 1]), Int(copy[o + 2]), Int(copy[o + 3]))
            })
        }
        func save(_ cg: CGImage?, _ name: String) {
            guard let cg else { return }
            try? NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent(name + ".png"))
        }
        func canvasPicture(_ v: some View, _ name: String) -> CGImage? {
            let ren = ImageRenderer(content: v.frame(width: canvasSize.width, height: canvasSize.height))
            ren.scale = 0.25
            let cg = ren.cgImage
            save(cg, name)
            return cg
        }
        func isRed(_ p: (Int, Int, Int, Int)) -> Bool { p.0 > 200 && p.1 < 60 && p.2 < 60 && p.3 > 200 }
        func isBlue(_ p: (Int, Int, Int, Int)) -> Bool { p.2 > 200 && p.0 < 60 && p.1 < 60 && p.3 > 200 }
        func isClear(_ p: (Int, Int, Int, Int)) -> Bool { p.3 < 20 }

        let red = RGBA(r: 1, g: 0, b: 0), blue = RGBA(r: 0, g: 0, b: 1)
        let clearTheme = Theme(name: "Clear", text: TextStyle(), background: .clear)
        let wide = SlideSize(w: 3840, h: 1080), tall = SlideSize(w: 1080, h: 1920)

        // 1. The model: the size survives a save, and the canvas's own size is stored as none.
        var p = Presentation(name: "Wide", groups: [SlideGroup(name: "Verse", color: .black, slides: [Slide(elements: [
            SlideElement(kind: .shape, box: Box(x: 100, y: 100, w: 200, h: 200), fill: blue), SlideElement(text: "Words")])])])
        p.slideSize = wide
        let back = (try? JSONEncoder().encode(p)).flatMap { try? JSONDecoder().decode(Presentation.self, from: $0) }
        r["size_survives_save"] = back?.slideSize == wide
        r["play_slides_carry_size"] = back?.ordered().first?.size == wide
        var std = p; std.slideSize = SlideSize(w: 1920, h: 1080)
        let stdBack = (try? JSONEncoder().encode(std)).flatMap { try? JSONDecoder().decode(Presentation.self, from: $0) }
        r["standard_is_stored_as_none"] = stdBack?.slideSize == nil && stdBack?.size == .standard
        r["size_is_clamped"] = SlideSize(w: 1, h: 1e9) == SlideSize(w: 64, h: 16384)

        // 2. Changing the size: what is placed keeps its share of the slide; theme-following text stays as it is.
        var q = Presentation(name: "Resize", groups: p.groups)
        q.resize(to: wide, scalingContents: true)
        let els = q.groups[0].slides[0].elements
        r["resize_scales_boxes"] = els[0].box == Box(x: 200, y: 100, w: 400, h: 200)
        r["resize_keeps_theme_text"] = els[1].box == .safe
        var k = Presentation(name: "Keep", groups: p.groups)
        k.resize(to: wide, scalingContents: false)
        r["resize_can_leave_contents"] = k.groups[0].slides[0].elements[0].box == Box(x: 100, y: 100, w: 200, h: 200) && k.slideSize == wide
        k.resize(to: nil, scalingContents: false)
        r["resize_back_to_standard"] = k.slideSize == nil
        r["theme_box_stretches"] = clearTheme.textBox(on: wide) == Box(x: 240, y: 90, w: 3360, h: 900)

        // 3. Where a sized slide lands: on the canvas, and on a screen of its own shape.
        let onCanvas = SlideFit.place(wide, in: CGRect(origin: .zero, size: canvasSize))
        r["wide_on_canvas"] = abs(onCanvas.scale - 0.5) < 1e-6 && abs(onCanvas.origin.x) < 1e-6 && abs(onCanvas.origin.y - 270) < 1e-6
        let wall = SlideFit.stage(for: CGSize(width: 3840, height: 1080))
        let onWall = SlideFit.place(wide, in: wall)
        r["wide_fills_wide_screen"] = abs(onWall.scale - 1) < 1e-6 && abs(onWall.origin.x + 960) < 1e-6 && abs(onWall.origin.y) < 1e-6
        r["stage_of_16_9_is_canvas"] = SlideFit.stage(for: CGSize(width: 1280, height: 720)) == CGRect(origin: .zero, size: canvasSize)

        // 4. Pixels on the canvas: a wide slide is letterboxed, a tall one pillarboxed, a standard one fills.
        var redSlide = Slide(); redSlide.background = red
        if let px = pixels(canvasPicture(SlideCanvas(slide: redSlide, theme: clearTheme, size: wide), "wide_on_canvas")) {
            r["wide_letterboxed"] = isRed(px.at(0.5, 0.5)) && isRed(px.at(0.01, 0.5)) && isRed(px.at(0.99, 0.5))
                && isClear(px.at(0.5, 0.1)) && isClear(px.at(0.5, 0.9)) && isRed(px.at(0.5, 0.3)) && isRed(px.at(0.5, 0.7))
        } else { r["wide_letterboxed"] = false }
        if let px = pixels(canvasPicture(SlideCanvas(slide: redSlide, theme: clearTheme, size: tall), "tall_on_canvas")) {
            r["tall_pillarboxed"] = isRed(px.at(0.5, 0.02)) && isRed(px.at(0.5, 0.98)) && isClear(px.at(0.2, 0.5)) && isClear(px.at(0.8, 0.5))
                && isRed(px.at(0.4, 0.5)) && isRed(px.at(0.6, 0.5))
        } else { r["tall_pillarboxed"] = false }
        if let px = pixels(canvasPicture(SlideCanvas(slide: redSlide, theme: clearTheme), "standard_on_canvas")) {
            r["standard_fills_canvas"] = isRed(px.at(0.01, 0.02)) && isRed(px.at(0.99, 0.98)) && isRed(px.at(0.5, 0.5))
        } else { r["standard_fills_canvas"] = false }

        // 5. An object keeps its place on the sized slide: a box in the right quarter of a 3840 wide slide.
        var marked = Slide(elements: [SlideElement(kind: .shape, box: Box(x: 2880, y: 0, w: 960, h: 1080), fill: blue)])
        marked.background = red
        if let px = pixels(canvasPicture(SlideCanvas(slide: marked, theme: clearTheme, size: wide), "object_on_wide")) {
            r["object_keeps_its_place"] = isBlue(px.at(0.875, 0.5)) && isRed(px.at(0.7, 0.5)) && isRed(px.at(0.1, 0.5))
        } else { r["object_keeps_its_place"] = false }

        // 6. The video outputs: on a 3840 by 1080 screen the wide slide fills the frame edge to edge, and a
        // standard slide drawn the old way is the canvas, nothing more.
        let wideOut = FrameCompositor.drawOverlay(AnyView(OverlaySlideCanvas(slide: marked, theme: clearTheme, size: wide)), scale: 0.25, stage: wall)
        save(wideOut, "output_wide_screen")
        if let px = pixels(wideOut) {
            r["output_is_screen_sized"] = px.w == 960 && px.h == 270
            r["output_wide_fills_screen"] = isRed(px.at(0.005, 0.02)) && isRed(px.at(0.005, 0.98)) && isBlue(px.at(0.995, 0.02)) && isBlue(px.at(0.995, 0.98))
                && isBlue(px.at(0.76, 0.5)) && isRed(px.at(0.74, 0.5))
        } else { r["output_is_screen_sized"] = false; r["output_wide_fills_screen"] = false }
        let stdOut = FrameCompositor.drawOverlay(AnyView(OverlaySlideCanvas(slide: redSlide, theme: clearTheme)), scale: 0.25,
                                                 stage: CGRect(origin: .zero, size: canvasSize))
        if let px = pixels(stdOut) {
            r["output_standard_unchanged"] = px.w == 480 && px.h == 270 && isRed(px.at(0.01, 0.02)) && isRed(px.at(0.99, 0.98))
        } else { r["output_standard_unchanged"] = false }
        // A standard slide on a wide screen's whole-screen drawing stays inside the canvas, bars clear.
        let stdOnWall = FrameCompositor.drawOverlay(AnyView(OverlaySlideCanvas(slide: redSlide, theme: clearTheme)), scale: 0.25, stage: wall)
        save(stdOnWall, "output_standard_on_wide_screen")
        if let px = pixels(stdOnWall) {
            r["output_standard_stays_on_canvas"] = isClear(px.at(0.1, 0.5)) && isClear(px.at(0.9, 0.5)) && isRed(px.at(0.3, 0.5)) && isRed(px.at(0.7, 0.5))
        } else { r["output_standard_stays_on_canvas"] = false }

        // 7. A snapshot knows when the output must draw the whole screen.
        var snap = OverlaySnapshot(defaultTheme: clearTheme)
        snap.slide = ShownSlide(slide: redSlide, theme: clearTheme)
        let plain = snap.widens
        snap.slide = ShownSlide(slide: redSlide, theme: clearTheme, size: wide)
        r["snapshot_widens_only_when_sized"] = !plain && snap.widens

        r["failed"] = r.compactMap { ($0.value as? Bool) == false ? $0.key : nil }.sorted()
        return r
    }
}
#endif
