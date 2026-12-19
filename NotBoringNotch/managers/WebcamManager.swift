//
//  WebcamManager.swift
//  NotBoringNotch
//
//  Created by Harsh Vardhan  Goswami  on 19/08/24.
//
import AVFoundation
import Defaults
import SwiftUI

final class WebcamManager: NSObject, ObservableObject {
    static let shared = WebcamManager()

    struct Camera: Identifiable {
        let id: String
        let name: String
    }

    @Published private(set) var cameras: [Camera] = []
    @Published private(set) var previewLayer: AVCaptureVideoPreviewLayer?
    @Published private(set) var isSessionRunning = false
    @Published private(set) var authorizationStatus = AVCaptureDevice.authorizationStatus(for: .video)
    var cameraAvailable: Bool {
        let preferred = Defaults[.preferredCamera]
        return preferred.isEmpty ? !cameras.isEmpty : cameras.contains { $0.id == preferred }
    }

    private let sessionQueue = DispatchQueue(label: "NotBoringNotch.Camera", qos: .userInitiated)
    // Owned by sessionQueue. Never start capture just because a camera was connected.
    private var session: AVCaptureSession?
    private var requested = false

    private override init() {
        super.init()
        for name in [AVCaptureDevice.wasConnectedNotification, AVCaptureDevice.wasDisconnectedNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(devicesChanged(_:)),
                                                   name: name, object: nil)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(devicesChanged(_:)),
                                               name: NSApplication.didBecomeActiveNotification, object: nil)
        checkCameraAvailability()
    }

    func checkAndRequestVideoAuthorization() {
        if AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined {
            AVCaptureDevice.requestAccess(for: .video) { [weak self] _ in self?.checkCameraAvailability() }
        } else {
            checkCameraAvailability()
        }
    }

    @objc private func devicesChanged(_ notification: Notification) {
        checkCameraAvailability()
    }

    func checkCameraAvailability() {
        sessionQueue.async { self.refresh() }
    }

    func startSession() {
        sessionQueue.async {
            self.requested = true
            self.refresh()
        }
    }

    func stopSession() {
        sessionQueue.async {
            self.requested = false
            self.tearDown()
        }
    }

    private func refresh() {
        let devices = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera],
            mediaType: .video, position: .unspecified
        ).devices
        let choices = devices.map { Camera(id: $0.uniqueID, name: $0.localizedName) }
        let status = AVCaptureDevice.authorizationStatus(for: .video)
        DispatchQueue.main.async {
            self.cameras = choices
            self.authorizationStatus = status
        }
        guard requested else { return }
        let preferred = Defaults[.preferredCamera]
        let selected = preferred.isEmpty
            ? (devices.first { $0.deviceType == .builtInWideAngleCamera } ?? devices.first)
            : devices.first { $0.uniqueID == preferred }
        guard status == .authorized, let selected else {
            requested = false
            tearDown()
            return
        }
        if let session, session.isRunning,
           (session.inputs.first as? AVCaptureDeviceInput)?.device.uniqueID == selected.uniqueID { return }
        tearDown()
        let capture = AVCaptureSession()
        guard let input = try? AVCaptureDeviceInput(device: selected), capture.canAddInput(input) else {
            requested = false
            return
        }
        capture.addInput(input)
        session = capture
        DispatchQueue.main.async {
            let layer = AVCaptureVideoPreviewLayer(session: capture)
            layer.videoGravity = .resizeAspectFill
            if let connection = layer.connection, connection.isVideoMirroringSupported {
                connection.automaticallyAdjustsVideoMirroring = false
                connection.isVideoMirrored = false
            }
            self.sessionQueue.async {
                guard self.requested, self.session === capture else { return }
                capture.startRunning()
                let started = capture.isRunning
                DispatchQueue.main.async {
                    self.isSessionRunning = started
                    self.previewLayer = started ? layer : nil
                }
                if !started {
                    self.requested = false
                    self.tearDown()
                }
            }
        }
    }

    private func tearDown() {
        guard let session else { return }
        self.session = nil
        if session.isRunning { session.stopRunning() }
        DispatchQueue.main.async {
            self.previewLayer = nil
            self.isSessionRunning = false
        }
    }
}
