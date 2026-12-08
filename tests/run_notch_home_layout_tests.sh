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
sizing = Path('Anchor/Models/Sizing.swift').read_text()
size_start = sizing.index('func notchShadowPaddingValue')
size_end = sizing.index('/// Determines whether a specific screen', size_start)
inset_constants = '\n'.join(
    line for line in sizing.splitlines()
    if line.startswith(('let openNotch', 'let notchShadowPadding', 'let dynamicIslandTopOffset:', 'let dynamicIslandShadowInset:'))
)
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
''' + inset_constants + '\n\n' + sizing[size_start:size_end] + r'''

struct ExpandedHome: View {
    let isPhysical: Bool
    let isPill: Bool
    let contentSize: CGSize

    var body: some View {
        let header = Color(nsColor: .orange).frame(height: 32)
        VStack(alignment: .leading, spacing: openNotchRowSpacing) {
            VStack {
                if !isPhysical { header }
            }
            HStack(alignment: .top, spacing: 12) {
                Color(nsColor: .purple).aspectRatio(1, contentMode: .fit)
                ControlRows(shouldShowControlHUDRow: false)
            }
            .padding(8)
            .clipped()
        }
        .padding(.top, isPhysical ? 36 : 0)
        .frame(minWidth: contentSize.width, alignment: .top)
        .padding([.horizontal, .bottom], openNotchEdgePadding)
        .overlay(alignment: .top) {
            if isPhysical { header.padding(.horizontal, openNotchEdgePadding) }
        }
        .background(Color(nsColor: .darkGray))
        .padding(.top, isPill ? dynamicIslandTopOffset : 0)
        .padding(.horizontal, isPill ? dynamicIslandShadowInset : 0)
        .padding(.bottom, (isPill ? dynamicIslandShadowInset : 0) + notchShadowPaddingStandard)
    }
}

@MainActor func checkExpandedWindow() {
    let configurations: [(physical: Bool, pill: Bool, height: CGFloat, expected: CGSize)] = [
        (true, false, 200, CGSize(width: 604, height: 266)),
        (false, false, 240, CGSize(width: 604, height: 270)),
        (false, true, 240, CGSize(width: 632, height: 290)),
    ]
    for display in configurations {
        let contentSize = CGSize(width: 580, height: display.height)
        let windowSize = expandedNotchWindowSize(
            contentSize: contentSize,
            physicalTopInset: display.physical ? 36 : 0,
            isDynamicIslandMode: display.pill,
            isMinimalistic: false
        )
        precondition(windowSize == display.expected, "Expanded window must include all surface and shadow insets")

        let view = ExpandedHome(isPhysical: display.physical, isPill: display.pill, contentSize: contentSize)
            .frame(width: windowSize.width, height: windowSize.height, alignment: .top)
            .background(.black)
        let image = NSBitmapImageRep(cgImage: ImageRenderer(content: view).cgImage!)
        let controlsX = Int(windowSize.width * 0.75)
        var headerHeight = 0
        var controlsHeight = 0
        for y in 0..<image.pixelsHigh {
            let pixel = image.colorAt(x: controlsX, y: y)!.usingColorSpace(.sRGB)!
            if pixel.redComponent > 0.8 && (0.2..<0.8).contains(pixel.greenComponent) && pixel.blueComponent < 0.25 {
                headerHeight += 1
            }
            if pixel.blueComponent > 0.8 && pixel.redComponent < 0.25 { controlsHeight += 1 }
        }
        precondition(headerHeight == 32 && controlsHeight == 40,
                     "Expected a complete header and playback row, got \(headerHeight) and \(controlsHeight)")
    }
    print("Expanded music Home fits its header and playback controls within the physical notch, external notch and pill windows.")
}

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
    @MainActor static func main() {
        check()
        checkExpandedWindow()
    }
}
''')
PY
xcrun swiftc -parse-as-library "$fixture/NotchHomeLayoutTests.swift" -o "$fixture/check"
"$fixture/check"
