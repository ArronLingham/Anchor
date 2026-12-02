import Combine
import Foundation

private enum Defaults {
    enum Key { case playVolumeChangeFeedback }
    struct Change { let newValue: Bool }
    static var enabled = false
    static var observers = 0
    static let subject = PassthroughSubject<Change, Never>()

    static subscript(_: Key) -> Bool { enabled }

    static func publisher(_: Key) -> AnyPublisher<Change, Never> {
        subject.prepend(Change(newValue: enabled))
            .handleEvents(receiveSubscription: { _ in observers += 1 },
                          receiveCancel: { observers -= 1 })
            .eraseToAnyPublisher()
    }

    static func setEnabled(_ enabled: Bool) {
        self.enabled = enabled
        subject.send(Change(newValue: enabled))
    }
}

private final class AVAudioPlayer {
    static var preparations = 0
    static var plays = 0
    static var stops = 0
    static var preparationBlock: (() -> Void)?
    var volume: Float = 0
    var currentTime: TimeInterval = 0

    init(contentsOf _: URL) throws {}
    func prepareToPlay() {
        Self.preparations += 1
        Self.preparationBlock?()
    }
    func play() { Self.plays += 1 }
    func stop() { Self.stops += 1 }
}

private extension VolumeFeedbackPlayer {
    func flush() { queue.sync {} }

    func holdQueue() -> DispatchSemaphore {
        let gate = DispatchSemaphore(value: 0)
        queue.async { precondition(gate.wait(timeout: .now() + 5) == .success) }
        return gate
    }
}

@main
enum VolumeFeedbackLifecycleTests {
    static func main() {
        let player = VolumeFeedbackPlayer()
        Defaults.setEnabled(true)
        player.playIfNeeded()
        player.flush()
        precondition(AVAudioPlayer.preparations == 0 && Defaults.observers == 0)

        player.setRouteActive(true)
        precondition(Defaults.observers == 1)
        let preferenceGate = player.holdQueue()
        player.playIfNeeded()
        Defaults.setEnabled(false)
        Defaults.setEnabled(true)
        preferenceGate.signal()
        player.flush()
        precondition(AVAudioPlayer.preparations == 0 && AVAudioPlayer.plays == 0)

        player.playIfNeeded()
        player.flush()
        precondition(AVAudioPlayer.preparations == 1 && AVAudioPlayer.plays == 1)
        Defaults.setEnabled(false)
        player.flush()
        precondition(AVAudioPlayer.stops == 1)

        Defaults.setEnabled(true)
        let routeGate = player.holdQueue()
        player.playIfNeeded()
        player.setRouteActive(false)
        precondition(Defaults.observers == 0)
        player.setRouteActive(true)
        player.playIfNeeded()
        routeGate.signal()
        player.flush()
        precondition(AVAudioPlayer.preparations == 2 && AVAudioPlayer.plays == 2)

        player.setRouteActive(false)
        player.flush()
        precondition(AVAudioPlayer.stops == 2 && Defaults.observers == 0)

        let preparing = DispatchSemaphore(value: 0)
        let resume = DispatchSemaphore(value: 0)
        AVAudioPlayer.preparationBlock = {
            preparing.signal()
            precondition(resume.wait(timeout: .now() + 5) == .success)
        }
        player.setRouteActive(true)
        player.playIfNeeded()
        precondition(preparing.wait(timeout: .now() + 5) == .success)
        Defaults.setEnabled(false)
        resume.signal()
        player.flush()
        precondition(AVAudioPlayer.preparations == 3 && AVAudioPlayer.plays == 2 && AVAudioPlayer.stops == 3)
        player.setRouteActive(false)
        print("Volume feedback preference, route, and revocation checks passed")
    }
}
