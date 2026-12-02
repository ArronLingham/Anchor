import Foundation

enum AppFeature {
    enum cameraPreview {
        static var isAvailable = true
    }
}

final class SessionActivity {
    static let shared = SessionActivity()
    var isActive = true
}

struct AVCaptureDevice {
    static var userPreferredCamera: Self?
    let uniqueID: String
}

extension Notification.Name {
    static let AVCaptureDeviceWasConnected = Self("CameraConnected")
    static let AVCaptureDeviceWasDisconnected = Self("CameraDisconnected")
}

final class CameraNotificationCenter {
    static let shared = CameraNotificationCenter()
    private(set) var observerCallbacks: [UUID: (Notification) -> Void] = [:]

    func addObserver(forName name: Notification.Name, object: Any?, queue: OperationQueue?,
                     using callback: @escaping (Notification) -> Void) -> UUID {
        let token = UUID()
        observerCallbacks[token] = callback
        return token
    }

    func removeObserver(_ token: UUID) {
        observerCallbacks.removeValue(forKey: token)
    }
}

final class TestPanel {
    var contentViewController: Int? = 1
    func orderOut(_ sender: Int?) {}
}

final class CameraPreviewFixture {
    enum State { case idle, waitingPermission, starting, running, denied, noCamera, unavailable }
    var presentationID = UUID()
    var isEmbeddedPresented = true
    var isPresented: Bool { isEmbeddedPresented }
    var permissionResolvedAt: Date?
    var panel: TestPanel? = TestPanel()
    var state: State = .idle
    var devices: [AVCaptureDevice] = []
    var discoveredDevices: [AVCaptureDevice] = []
    var selectedDeviceID: String?
    var session: Int?
    var sessionRequest: SessionRequest?
    var deviceObservers: [UUID] = []
    var discoveryCount = 0
    var sessionChanges = 0

    struct SessionRequest { var isCancelled = false }
    func removeMonitors() {}
    func stopSession() {
        session = nil
        sessionRequest = nil
    }
    func startSession() {
        installDeviceObservers()
        session = 1
        sessionRequest = SessionRequest()
        state = .starting
    }
    func refreshDevices() {
        devices = discoveredDevices
        discoveryCount += 1
    }
}

@main
enum UtilityCameraPreviewLifecycleTests {
    static func main() {
        let preview = CameraPreviewFixture()
        let original = AVCaptureDevice(uniqueID: "original")
        let alternate = AVCaptureDevice(uniqueID: "alternate")
        let staleID = preview.presentationID

        preview.startSession()
        preview.state = .running
        preview.devices = [original, alternate]
        preview.selectedDeviceID = original.uniqueID
        preview.selectCamera(alternate.uniqueID, presentationID: staleID)
        precondition(preview.sessionChanges == 1)
        precondition(AVCaptureDevice.userPreferredCamera?.uniqueID == alternate.uniqueID)

        let queuedNotifications = Array(CameraNotificationCenter.shared.observerCallbacks.values)
        precondition(queuedNotifications.count == 2)
        preview.hide()
        precondition(CameraNotificationCenter.shared.observerCallbacks.isEmpty)
        preview.selectCamera(original.uniqueID, presentationID: staleID)
        precondition(preview.selectedDeviceID == nil)
        precondition(AVCaptureDevice.userPreferredCamera?.uniqueID == alternate.uniqueID)

        preview.isEmbeddedPresented = true
        preview.startSession()
        preview.state = .running
        preview.devices = [original, alternate]
        preview.selectedDeviceID = alternate.uniqueID
        preview.discoveredDevices = [original]
        let currentID = preview.presentationID

        preview.selectCamera(original.uniqueID, presentationID: staleID)
        for notify in queuedNotifications {
            notify(Notification(name: .AVCaptureDeviceWasDisconnected))
        }
        precondition(preview.discoveryCount == 0 && preview.sessionChanges == 1)
        precondition(preview.selectedDeviceID == alternate.uniqueID)
        precondition(AVCaptureDevice.userPreferredCamera?.uniqueID == alternate.uniqueID)

        AppFeature.cameraPreview.isAvailable = false
        preview.selectCamera(original.uniqueID, presentationID: currentID)
        preview.handleDevicesChanged(presentationID: currentID)
        precondition(preview.discoveryCount == 0 && preview.sessionChanges == 1)
        AppFeature.cameraPreview.isAvailable = true

        SessionActivity.shared.isActive = false
        preview.selectCamera(original.uniqueID, presentationID: currentID)
        preview.handleDevicesChanged(presentationID: currentID)
        precondition(preview.discoveryCount == 0 && preview.sessionChanges == 1)
        SessionActivity.shared.isActive = true

        preview.handleDevicesChanged(presentationID: currentID)
        precondition(preview.discoveryCount == 1 && preview.sessionChanges == 2)
        precondition(preview.selectedDeviceID == original.uniqueID)
        precondition(AVCaptureDevice.userPreferredCamera?.uniqueID == alternate.uniqueID)

        preview.selectCamera(alternate.uniqueID, presentationID: currentID)
        precondition(preview.selectedDeviceID == original.uniqueID)
        preview.selectCamera(original.uniqueID, presentationID: currentID)
        precondition(preview.sessionChanges == 2)
        precondition(AVCaptureDevice.userPreferredCamera?.uniqueID == original.uniqueID)

        preview.stopSession()
        preview.devices = [original, alternate]
        preview.selectCamera(alternate.uniqueID, presentationID: currentID)
        precondition(preview.selectedDeviceID == original.uniqueID)
        precondition(AVCaptureDevice.userPreferredCamera?.uniqueID == original.uniqueID)

        preview.startSession()
        preview.state = .running
        preview.discoveredDevices = []
        preview.handleDevicesChanged(presentationID: currentID)
        precondition(preview.state == .noCamera && preview.session == nil)
        preview.discoveredDevices = [original]
        preview.handleDevicesChanged(presentationID: currentID)
        precondition(preview.state == .starting && preview.session != nil)
        precondition(AVCaptureDevice.userPreferredCamera?.uniqueID == original.uniqueID)
        print("Utility camera preview lifecycle checks passed")
    }
}
