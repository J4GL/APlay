// impl: PLAY-THUMB-006 · PLAY-CLOCK-004 — which second of the colour-bars
// fixture a picture shows.
//
// TEST-001 gives every second of the fixture one flat background colour, so a
// screenshot's background is a timestamp. Compare it against the player's own
// picture of a known second, never against the palette table: libvlc's
// conversion is not ffmpeg's or AVFoundation's.

import AppKit
import XCTest

typealias PictureColour = (r: Double, g: Double, b: Double)

/// The background, away from the numeral, its circle and the border: 10-25 %
/// in from the left, at mid-height, where every frame of the fixture is one
/// flat colour — and clear of the HUD's top and bottom gradients, which
/// darken the video view whenever the HUD is up.
func backgroundColour(of element: XCUIElement) -> PictureColour {
    let image = element.screenshot().image
    guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else {
        XCTFail("no bitmap for \(element.identifier)")
        return (0, 0, 0)
    }
    var r = 0.0, g = 0.0, b = 0.0, n = 0.0
    for y in Int(Double(rep.pixelsHigh) * 0.45)..<Int(Double(rep.pixelsHigh) * 0.55) {
        for x in Int(Double(rep.pixelsWide) * 0.10)..<Int(Double(rep.pixelsWide) * 0.25) {
            guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
            r += c.redComponent; g += c.greenComponent; b += c.blueComponent; n += 1
        }
    }
    return n > 0 ? (r / n * 255, g / n * 255, b / n * 255) : (0, 0, 0)
}

/// The largest per-channel difference, on the 0-255 scale the tolerances use.
func channelDistance(_ a: PictureColour, _ b: PictureColour) -> Double {
    max(abs(a.r - b.r), abs(a.g - b.g), abs(a.b - b.b))
}
