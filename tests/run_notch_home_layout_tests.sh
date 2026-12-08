#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
fixture=$(mktemp -d)
trap 'rm -rf "$fixture"' EXIT
python3 - "$fixture/NotchHomeLayoutTests.swift" <<'PY'
from pathlib import Path
import sys

source = Path('Anchor/Components/Notch/NotchHomeView.swift').read_text()
start = source.index('    var body: some View {', source.index('struct MusicControlsView: View'))
end = source.index('    private func songInfo(width:', start)
Path(sys.argv[1]).write_text('''import AppKit
import SwiftUI

struct NotchMusicProgressFooter: View {
    let line: String
    let hasSession: Bool
    var body: some View { Color(nsColor: .red).frame(height: 22) }
}

struct ControlRows: View {
    let shouldShowControlHUDRow: Bool
    private let musicManager = (currentLyrics: "A lyric", hasActiveSession: true)
    private var musicSlider: some View { Color(nsColor: .green).frame(height: 36) }
    private var playbackControls: some View { Color(nsColor: .blue).frame(height: 40) }
    private var controlHUDRow: some View { Color(nsColor: .blue).frame(height: 22) }
    private func songInfo(width: CGFloat) -> some View { Color(nsColor: .yellow).frame(width: width, height: 32) }
''' + source[start:end] + '''}

@MainActor func check() {
    for width in [CGFloat(180), 240, 388] {
        for showsHUD in [false, true] {
            let view = ControlRows(shouldShowControlHUDRow: showsHUD).frame(width: width)
            // The parent can first propose a smaller height during expansion.
            // The controls must report the actual height needed by all rows.
            let size = NSHostingController(rootView: view).sizeThatFits(in: CGSize(width: width, height: 126))
            let renderer = ImageRenderer(content: view.frame(height: size.height, alignment: .topLeading).background(.black))
            let image = NSBitmapImageRep(cgImage: renderer.cgImage!)
            var rowHeights = [0, 0, 0]
            for y in 0..<image.pixelsHigh {
                guard let color = image.colorAt(x: image.pixelsWide / 2, y: y)?.usingColorSpace(.sRGB) else { continue }
                if color.greenComponent > 0.75 && color.redComponent < 0.25 { rowHeights[0] += 1 }
                if color.redComponent > 0.75 && color.greenComponent < 0.25 { rowHeights[1] += 1 }
                if color.blueComponent > 0.75 && color.redComponent < 0.25 { rowHeights[2] += 1 }
            }
            precondition(rowHeights == [36, 22, showsHUD ? 22 : 40],
                         "Expected complete progress, lyrics, and controls rows at width \\(width), got \\(rowHeights)")
        }
    }
    print("Notch homepage progress, lyrics and controls render without overlap at three widths.")
}

@main struct NotchHomeLayoutTests {
    @MainActor static func main() { check() }
}
''')
PY
xcrun swiftc -parse-as-library "$fixture/NotchHomeLayoutTests.swift" -o "$fixture/check"
"$fixture/check"
