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
            for status in [(false, false, false), (true, false, false), (false, true, false),
                           (false, false, true), (true, true, false), (true, true, true)] {
                let (recording, microphone, focus) = status
                for occupiedWingWidth: CGFloat in [0, 56] {
                    let view = Color.clear.frame(width: 600, height: 75)
                        .overlay(alignment: .top) {
                            PhysicalNotchStatusBand(cutoutWidth: 160, bandHeight: 32,
                                                    occupiedWingWidth: occupiedWingWidth) {
                                HStack(spacing: 4) {
                                    if focus {
                                        Color.purple.frame(width: 120, height: 10)
                                            .physicalNotchStatusCapsule(height: 32, backdrop: .black)
                                    }
                                    if recording {
                                        Circle().fill(.red).frame(width: 10, height: 10)
                                            .frame(width: 32)
                                            .physicalNotchStatusCapsule(height: 32, backdrop: .black)
                                    }
                                }
                            } trailing: {
                                if microphone {
                                    Circle().fill(.orange).frame(width: 10, height: 10)
                                        .frame(width: 32)
                                        .physicalNotchStatusCapsule(height: 32, backdrop: .black)
                                }
                            }
                        }
                    let renderer = ImageRenderer(content: view)
                    renderer.scale = scale
                    guard let image = renderer.cgImage else { preconditionFailure("Could not render status band") }
                    let bitmap = NSBitmapImageRep(cgImage: image)
                    func alpha(_ x: CGFloat, _ y: CGFloat) -> CGFloat {
                        bitmap.colorAt(x: Int(x * scale), y: Int(y * scale))?.alphaComponent ?? -1
                    }
                    if recording { precondition(alpha(200 - occupiedWingWidth, 16) == 1) }
                    precondition(alpha(400 + occupiedWingWidth, 16) == (microphone ? 1 : 0))
                    precondition(alpha(115 - occupiedWingWidth, 16) == (focus ? 1 : 0))
                    precondition(alpha(300, 16) == 0, "Leave the hardware cutout clear")
                    if occupiedWingWidth > 0 {
                        precondition(alpha(198, 16) == 0 && alpha(402, 16) == 0, "Reserve music wings")
                    }
                    precondition((Int(32 * scale)..<bitmap.pixelsHigh).allSatisfy { y in
                        (0..<bitmap.pixelsWide).allSatisfy { x in
                            bitmap.colorAt(x: x, y: y)?.alphaComponent == 0
                        }
                    }, "Status indicators must never paint below the hardware band")
                }
            }
        }
        print("Physical notch status band: Focus, privacy indicators, and music coexistence passed at 1× and 2×")
    }
}
