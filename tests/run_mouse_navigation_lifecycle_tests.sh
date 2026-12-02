#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
output=$(mktemp -d)
trap 'rm -rf "$output"' EXIT
services=Packages/AnchorUtilities/Sources/AnchorUtilities/Services
python3 - "$services/MouseNavigation/MouseNavigationService.swift" "$output/MouseNavigationService.swift" <<'PYTHON'
from pathlib import Path
import sys

source = Path(sys.argv[1]).read_text()
start = source.index('        let mask = ')
end = source.index('\n        ) else {', start)
source = source[:start] + '        guard let tap = Self.fixturePort()' + source[end + len('\n        )'):]
source = source.replace('NSWorkspace.shared.notificationCenter', 'MouseNavigationFixture.notifications')
source = source.replace('AXIsProcessTrusted()', 'MouseNavigationFixture.trusted')
source = source.replace('CGEvent.tapEnable(tap: tap, enable: true)', 'Self.fixtureEnable(tap)')
source = source.replace('CGEvent.tapEnable(tap: tap, enable: false)', 'Self.fixtureDisable(tap)')
source = source.replace('CGEventSource.buttonState(.hidSystemState, button: button)',
                        'MouseNavigationFixture.held.contains(button.rawValue)')
source = source.replace('DispatchQueue.global(qos: .utility).async', 'MouseNavigationFixture.queue')
start = source.index('    private static func registeredWebURLHandlers(')
end = source.index('    private enum MenuPressOutcome', start)
source = source[:start] + '''
    private static func registeredWebURLHandlers(whileCurrent isCurrent: () -> Bool = { true }) -> Set<String>? {
        guard isCurrent() else { return nil }
        MouseNavigationFixture.lookupCount += 1
        return [MouseNavigationFixture.webHandler]
    }

''' + source[end:]
source = source.replace('NSWorkspace.shared.frontmostApplication?.processIdentifier',
                        'MouseNavigationFixture.foregroundPID')
source = source.replace('NSWorkspace.shared.frontmostApplication?.bundleIdentifier',
                        'MouseNavigationFixture.frontmost')
source = source.replace('self.perform(direction)', 'MouseNavigationFixture.actions.append(direction)')
source += '''
extension MouseNavigationService {
    private static func fixturePort() -> CFMachPort? {
        CFMachPortCreate(kCFAllocatorDefault, { _, _, _, _ in }, nil, nil)
    }

    private static func fixtureEnable(_ tap: CFMachPort) { MouseNavigationFixture.rearmCount += 1 }

    private static func fixtureDisable(_ tap: CFMachPort) {}

    var fixtureHasObservers: Bool { keyboardObserver != nil || !webHandlerObservers.isEmpty }
    var fixtureObservesSession: Bool { sessionObserver != nil }
    var fixtureDraining: Bool { isDraining && drainTimer != nil }
    var fixtureHandlers: Set<String> { webURLHandlers }
    func fixtureDrainTick() { if let registration { reconcileDrain(for: registration) } }

    func fixtureDelivery() -> (CGEventType, UInt32) -> Bool {
        let registration = registration!
        return { type, button in
            let event: CGEvent
            if let mouseButton = CGMouseButton(rawValue: button), button != 0 {
                event = CGEvent(mouseEventSource: nil, mouseType: type,
                                mouseCursorPosition: .zero, mouseButton: mouseButton)!
            } else {
                event = CGEvent(source: nil)!
            }
            event.setIntegerValueField(.mouseEventButtonNumber, value: Int64(button))
            return self.handle(type: type, event: event, registration: registration) == nil
        }
    }
}
'''
Path(sys.argv[2]).write_text(source)
PYTHON
sed 's/static let shared = SessionActivity()/static let shared = SessionActivity(center: MouseNavigationFixture.notifications, initialIsActive: { false })/' \
    "$services/SessionActivity.swift" > "$output/SessionActivity.swift"
swiftc -module-cache-path "$output/cache" -swift-version 5 \
    "$output/SessionActivity.swift" "$services/SessionActivitySupport.swift" \
    "$services/MouseNavigation/MouseNavigationSupport.swift" "$services/MouseNavigation/MouseNavigationKeys.swift" \
    "$output/MouseNavigationService.swift" tests/MouseNavigationLifecycleTests.swift -o "$output/check"
"$output/check"
