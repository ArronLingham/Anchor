#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
ai_test_output=$(mktemp -d)
trap 'rm -rf "$ai_test_output"' EXIT
swiftc Anchor/Managers/Assistant/AIAssistantSession.swift tests/AIAssistantSessionTests.swift \
  -o "$ai_test_output/check"
"$ai_test_output/check"

cat > "$ai_test_output/Defaults.swift" <<'SWIFT'
@_exported import Combine
import Foundation

public enum Defaults {
    public protocol Serializable: Codable {}
    public struct Key<Value> {
        let name: String
        let defaultValue: Value
        public init(_ name: String, default value: Value) {
            self.name = name
            defaultValue = value
        }
    }

    public struct Change<Value> { public let newValue: Value }
    public enum ObservationOption { case initial }
    private static let lock = NSLock()
    private static var values: [String: Any] = [:]
    private static let changes = PassthroughSubject<(String, Any), Never>()

    public static subscript<Value>(_ key: Key<Value>) -> Value {
        get { lock.withLock { values[key.name] as? Value ?? key.defaultValue } }
        set {
            lock.withLock { values[key.name] = newValue }
            changes.send((key.name, newValue))
        }
    }

    public static func publisher<Value>(_ key: Key<Value>, options: [ObservationOption]) -> AnyPublisher<Change<Value>, Never> {
        changes.filter { $0.0 == key.name }
            .compactMap { ($0.1 as? Value).map { Change(newValue: $0) } }
            .eraseToAnyPublisher()
    }

    public static func observe<Value>(_ key: Key<Value>, _ observer: @escaping (Change<Value>) -> Void) -> AnyCancellable {
        publisher(key, options: []).sink(receiveValue: observer)
    }
}

private var fixtureObservations: [AnyCancellable] = []
extension AnyCancellable {
    public func tieToLifetime(of owner: AnyObject) { fixtureObservations.append(self) }
}
SWIFT
swiftc -emit-library -emit-module -module-name Defaults "$ai_test_output/Defaults.swift" -o "$ai_test_output/libDefaults.dylib"
swiftc -I "$ai_test_output" -L "$ai_test_output" -lDefaults \
  -Xlinker -rpath -Xlinker "$ai_test_output" \
  Anchor/Managers/Assistant/{AIAssistantManager,AIAssistantSession,AIProtocol}.swift \
  tests/AIAssistantCredentialLifecycleTests.swift -o "$ai_test_output/manager-check"
"$ai_test_output/manager-check"
