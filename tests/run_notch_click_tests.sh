#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
click_test_dir=$(mktemp -d)
trap 'rm -rf "$click_test_dir"' EXIT
python3 - "$click_test_dir" <<'PYTHON'
from pathlib import Path
import sys

source = Path("Packages/AnchorUtilities/Sources/AnchorUtilities/UI/Notch/NotchNoticeView.swift").read_text()
title = source.split("public struct NotchTrackTitle", 1)[1].split("/// Feedback", 1)[0]
(Path(sys.argv[1]) / "NotchTrackTitle.swift").write_text("import SwiftUI\npublic struct NotchTrackTitle" + title)
PYTHON
swiftc Anchor/Models/PlaybackState.swift Anchor/Models/NotchTrackNotice.swift \
    Anchor/Models/NotchClickRegion.swift Anchor/Helpers/NotchInteractionSurface.swift \
    Anchor/Components/Notch/AnchorWindow.swift Anchor/Components/Notch/NotchActivityBackdrop.swift \
    Anchor/Components/Notch/PhysicalNotchStatusBand.swift Anchor/Components/Notch/NotchShape.swift \
    "$click_test_dir/NotchTrackTitle.swift" \
    tests/NotchClickRoutingTests.swift tests/NotchActivityBackdropTests.swift \
    -o "$click_test_dir/check"
"$click_test_dir/check"
