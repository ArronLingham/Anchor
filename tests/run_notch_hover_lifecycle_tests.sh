#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
output=$(mktemp -d)
trap 'rm -rf "$output"' EXIT
python3 - "$output" <<'PY'
from pathlib import Path
import sys

source = Path("Anchor/Managers/Input/NotchHoverManager.swift").read_text()
source = source.replace("import Defaults\n", "").replace("NSEvent", "FixtureEvent")
start = source.index("    private func currentDisplays()")
end = source.index("    private func publish(", start)
source = source[:start] + """
    private func currentDisplays() -> [NotchHoverGeometry.Display] {
        [.init(name: "Built-in", frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
               closedNotchSize: CGSize(width: 180, height: 35))]
    }

""" + source[end:]
output = Path(sys.argv[1])
(output / "NotchHoverManager.swift").write_text(source)

delegate = Path("Anchor/AnchorApp.swift").read_text()
start = delegate.index("    @objc func onScreenLocked")
end = delegate.index("    private func hideWindowsForLock", start)
transitions = delegate[start:end].replace("@objc ", "")
transitions = transitions.replace("DispatchQueue.main.asyncAfter(deadline: .now() + 1.0)", "afterUnlock")
(output / "IslandLockMethods.swift").write_text(
    "import Foundation\n\nextension IslandLockFixture {\n" + transitions + "}\n"
)

start = delegate.index("    private var notchWindowTargets:")
end = delegate.index("    private func calculateRequiredNotchSize", start)
resize = delegate[start:end].replace("    private func updateWindowSize", "    func updateWindowSize")
start = resize.index("    func notchRetainsPointer")
end = resize.index("    private func layoutNotchWindow", start)
resize = resize[:start] + resize[end:]
resize = resize.replace("    private var notchTransitionResizeTask: Task<Void, Never>?\n", "")
resize = resize.replace("try? await Task.sleep(for: .milliseconds(350))", "await self?.waitForTabTransition()")
start = delegate.index("    func ensureExpandedNotchWindowSize")
end = delegate.index("    private func resizeWindow(", start)
(output / "NotchResizeMethods.swift").write_text(
    "import Foundation\n\nextension NotchResizeFixture {\n" + resize + delegate[start:end] + "}\n"
)

model = Path("Anchor/Models/AnchorViewModel.swift").read_text()
start = model.index("    func open()")
end = model.index("    private func calculateDynamicNotchSize()", start)
transition_start = model.index("    private func transitionNotch(")
transition_end = model.index("    private var helloCloseScheduled", transition_start)
transition = model[transition_start:transition_end].replace("private func transitionNotch", "func transitionNotch")
transition = transition.replace(" || Defaults[.notchAnimationProfile] == .instant", "")
(output / "NotchOpenMethod.swift").write_text(
    "import Foundation\n\nextension AnchorViewModel {\n" + model[start:end] + transition + "}\n"
)
PY
xcrun swiftc -swift-version 5 "$output"/{NotchHoverManager,IslandLockMethods,NotchResizeMethods,NotchOpenMethod}.swift Anchor/Managers/Input/NotchHoverGeometry.swift tests/NotchHoverLifecycleTests.swift -o "$output/check"
"$output/check"
