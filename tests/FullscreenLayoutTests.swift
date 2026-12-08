import Foundation
import CoreGraphics

@main struct FullscreenLayoutTests {
    static func main() {
        for size in [CGSize(width: 1390, height: 876), CGSize(width: 1840, height: 1000),
                     CGSize(width: 700, height: 1200), CGSize(width: 2240, height: 590)] {
            let bounds = CGRect(origin: .zero, size: size)
            let centered = FullScreenPlayerLayout.frames(in: size, lyricsVisible: false)
            let split = FullScreenPlayerLayout.frames(in: size, lyricsVisible: true)
            let lyrics = split.lyrics!
            precondition(centered.lyrics == nil)
            precondition(abs(centered.artwork.midX - size.width / 2) < 0.01)
            precondition(centered.artwork.size == split.artwork.size)
            precondition(split.artwork.maxX < size.width / 2 && lyrics.minX > size.width / 2)
            precondition(bounds.contains(lyrics) && bounds.contains(split.artwork))
            precondition(lyrics.width == split.artwork.width && lyrics.minY > split.artwork.minY)
        }

        // Preserve the desktop artwork and lyrics positions measured before
        // retiring the general-purpose layout editor.
        let baseline = FullScreenPlayerLayout.frames(in: CGSize(width: 1390, height: 876), lyricsVisible: true)
        precondition(abs(baseline.artwork.minX - 20.6) < 0.01)
        precondition(abs(baseline.artwork.minY - 14) < 0.01)
        precondition(abs(baseline.artwork.width - 670.4) < 0.01)
        precondition(abs(baseline.lyrics!.minX - 699) < 0.01)
        precondition(abs(baseline.lyrics!.minY - 51.6) < 0.01)

        var shake = FullScreenMouseShake()
        for i in 0..<15 {
            precondition(!shake.update(x: 40, y: 2, at: Double(i) * 0.05))
        }
        for i in 0..<8 {
            precondition(!shake.update(x: i.isMultiple(of: 2) ? 40 : -40, y: 0, at: 1 + Double(i) * 0.3))
        }
        shake = FullScreenMouseShake()
        for i in 0..<5 {
            let detected = shake.update(x: i.isMultiple(of: 2) ? 40 : -40, y: 2, at: Double(i) * 0.08)
            precondition(detected == (i == 4))
        }
        print("Passed: shared full-screen layout on laptop, widescreen, portrait and ultrawide displays, plus mouse shake.")
    }
}
