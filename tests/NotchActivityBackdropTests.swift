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
        checkNotificationWingsAndTitle()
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

    private static func checkNotificationWingsAndTitle() {
        for (cutoutWidth, bandHeight): (CGFloat, CGFloat) in [(112, 26), (185, 32), (206, 38)] {
            for scale: CGFloat in [1, 2] {
                let width: CGFloat = 680
                let center = width / 2
                let reserved: CGFloat = 56
                let height = bandHeight + NotchTrackTitle.height

                func render(title: String?, feedback: Bool) -> NSBitmapImageRep {
                    let view = VStack(spacing: 0) {
                        ZStack {
                            if feedback {
                                NotchActivityWings(spacing: 4) {
                                    Color.yellow.frame(width: 40, height: 10)
                                    Color.clear.frame(width: cutoutWidth)
                                    Color.blue.frame(width: 110, height: 16)
                                }
                                .environment(\.physicalNotchActivityBand,
                                              PhysicalNotchActivityBand(cutoutWidth: cutoutWidth,
                                                                        height: bandHeight, reservedWing: reserved))
                            }
                            HStack(spacing: 4) {
                                Color.red.frame(width: 22, height: 22)
                                Color.clear.frame(width: cutoutWidth)
                                Color.green.frame(width: 44, height: 12)
                            }
                            // Keep the camera at the same centre with an asymmetric row.
                            .offset(x: 11)
                        }
                        .frame(height: bandHeight)
                        if let title {
                            NotchTrackTitle(title: title)
                                .frame(width: cutoutWidth + 24)
                                .background(.black, in: NotchShape(topCornerRadius: 0, bottomCornerRadius: 10))
                        }
                    }
                    .frame(width: width, height: height, alignment: .top)
                    let renderer = ImageRenderer(content: view)
                    renderer.scale = scale
                    guard let image = renderer.cgImage else { preconditionFailure("Could not render physical notification") }
                    return NSBitmapImageRep(cgImage: image)
                }

                let resting = render(title: nil, feedback: false)
                let alert = render(title: nil, feedback: true)
                let track = render(title: String(repeating: "A long new song title ", count: 8), feedback: true)
                let differentTrack = render(title: "Another song", feedback: true)
                let returned = render(title: nil, feedback: false)

                func pixel(_ bitmap: NSBitmapImageRep, _ x: CGFloat, _ y: CGFloat) -> NSColor? {
                    bitmap.colorAt(x: Int(x * scale), y: Int(y * scale))
                }
                let left = center - cutoutWidth / 2 - 16
                let right = center + cutoutWidth / 2 + 16
                precondition(pixel(resting, left, bandHeight / 2)?.alphaComponent == 1)
                precondition(pixel(resting, right, bandHeight / 2)?.alphaComponent == 1)
                for x in [left, right] {
                    let original = pixel(resting, x, bandHeight / 2)
                    for frame in [alert, track, differentTrack, returned] {
                        precondition(pixel(frame, x, bandHeight / 2) == original, "A notice moved a music wing")
                    }
                }
                precondition(pixel(alert, center - cutoutWidth / 2 - reserved - 16, bandHeight / 2)?.alphaComponent == 1)
                precondition(pixel(alert, center + cutoutWidth / 2 + reserved + 16, bandHeight / 2)?.alphaComponent == 1)
                precondition(pixel(track, center, bandHeight / 2)?.alphaComponent == 0, "Camera clearance")
                for frame in [resting, alert, returned] {
                    precondition(pixel(frame, center, bandHeight + 8)?.alphaComponent == 0, "Residual footer")
                }
                precondition(pixel(track, center, bandHeight + 8)?.alphaComponent == 1)
                precondition(pixel(track, center - cutoutWidth / 2 - reserved, bandHeight + 8)?.alphaComponent == 0)
                let outline = PhysicalClosedNotchShape(bandHeight: bandHeight, footerWidth: cutoutWidth + 24)
                    .path(in: CGRect(x: 0, y: 0, width: width, height: height))
                precondition(outline.contains(CGPoint(x: center, y: bandHeight + 8)))
                precondition(!outline.contains(CGPoint(x: left - reserved, y: bandHeight + 8)))
            }
        }
        print("Physical notch feedback and title: stable wings, camera clearance, and footer hit area passed")
    }

}
