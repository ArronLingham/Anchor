import AppKit
import SwiftUI

@MainActor
enum NotchActivityBackdropTests {
    private struct Fixture: View {
        let size: CGSize
        let showsActivity: Bool
        let alwaysVisible: Bool

        var body: some View {
            Color.clear.frame(width: size.width, height: size.height)
                .overlay(alignment: .bottom) {
                    if showsActivity {
                        Color.white.frame(width: 12, height: 12)
                            .requestsNotchActivityBackdrop()
                    }
                }
                .notchActivityBackdrop(Color(white: 34.0 / 255), alwaysVisible: alwaysVisible)
        }
    }

    static func run() {
        // SwiftUI can reserve extra space while the closing tab animates out.
        // Exercise a layout that extends past the cutout even with no content.
        let size = CGSize(width: 183, height: 52)
        var checks = 0
        for scale: CGFloat in [1, 2] {
            for scheme: ColorScheme in [.light, .dark] {
                let idle = Fixture(size: size, showsActivity: false, alwaysVisible: false)
                let renderer = ImageRenderer(content: idle.environment(\.colorScheme, scheme))
                renderer.scale = scale

                func render(showsActivity: Bool = false, alwaysVisible: Bool = false) -> NSBitmapImageRep {
                    let view = Fixture(size: size, showsActivity: showsActivity, alwaysVisible: alwaysVisible)
                    renderer.content = view.environment(\.colorScheme, scheme)
                    guard let image = renderer.cgImage else { preconditionFailure("Could not render notch") }
                    return NSBitmapImageRep(cgImage: image)
                }

                func isTransparent(_ bitmap: NSBitmapImageRep) -> Bool {
                    (0..<bitmap.pixelsHigh).allSatisfy { y in
                        (0..<bitmap.pixelsWide).allSatisfy { x in
                            bitmap.colorAt(x: x, y: y)?.alphaComponent == 0
                        }
                    }
                }

                func hasBacking(_ bitmap: NSBitmapImageRep) -> Bool {
                    // The activity is centered. A sample near the left edge
                    // proves that its backing, rather than its icon, rendered.
                    bitmap.colorAt(x: Int(4 * scale), y: Int(42 * scale))?.alphaComponent == 1
                }

                precondition(isTransparent(render()), "Idle input space must be entirely transparent")
                precondition(hasBacking(render(showsActivity: true)), "A visible closed activity must retain its backing")
                precondition(isTransparent(render()), "Removing the activity must clear all backing pixels")
                precondition(hasBacking(render(alwaysVisible: true)), "Expanded and simulated notches keep their backing")
                precondition(isTransparent(render()), "Returning to idle must leave no residual backing")
                checks += 5
            }
        }
        print("Notch backdrop: \(checks) pixel checks passed at 1× and 2× in light and dark mode")
        checkPhysicalStatusBand()
    }

    private static func checkPhysicalStatusBand() {
        for scale: CGFloat in [1, 2] {
            for recording in [false, true] {
                for microphone in [false, true] {
                    for music in [false, true] {
                        let wingWidth: CGFloat = music ? 56 : 0
                        let view = Color.clear.frame(width: 400, height: 75)
                            .overlay(alignment: .top) {
                                PhysicalNotchStatusBand(
                                    cutoutWidth: 160, bandHeight: 38, occupiedWingWidth: wingWidth,
                                    leadingWidth: recording ? 32 : 0, trailingWidth: microphone ? 32 : 0,
                                    backdrop: .black
                                ) {
                                    Circle().fill(.red).frame(width: 10, height: 10)
                                } trailing: {
                                    Circle().fill(.orange).frame(width: 10, height: 10)
                                }
                            }
                        let renderer = ImageRenderer(content: view)
                        renderer.scale = scale
                        guard let image = renderer.cgImage else { preconditionFailure("Could not render status band") }
                        let bitmap = NSBitmapImageRep(cgImage: image)
                        func alpha(_ x: CGFloat, _ y: CGFloat) -> CGFloat {
                            bitmap.colorAt(x: Int(x * scale), y: Int(y * scale))?.alphaComponent ?? -1
                        }
                        precondition(alpha(100 - wingWidth, 19) == (recording ? 1 : 0))
                        precondition(alpha(300 + wingWidth, 19) == (microphone ? 1 : 0))
                        precondition(alpha(200, 19) == 0, "Leave the hardware cutout clear")
                        if music { precondition(alpha(100, 19) == 0 && alpha(300, 19) == 0) }
                        precondition((Int(38 * scale)..<bitmap.pixelsHigh).allSatisfy { y in
                            (0..<bitmap.pixelsWide).allSatisfy { x in
                                bitmap.colorAt(x: x, y: y)?.alphaComponent == 0
                            }
                        }, "Privacy indicators must never paint below the hardware band")
                    }
                }
            }
        }
        print("Physical notch status band: recording, microphone, idle, and music coexistence passed at 1× and 2×")
    }
}
