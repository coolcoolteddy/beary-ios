import UIKit
import AVFoundation
import Mantis

// Only preview-layer geometry lives on main. Serialize input changes, session
// start/stop and capture completion, including late delegate notifications.
private final class LightSession: NSObject, AVCapturePhotoCaptureDelegate {
    let session = AVCaptureSession()
    let queue = DispatchQueue(label: "beary.camera.light", qos: .userInitiated)
    private let output = AVCapturePhotoOutput()
    private var input: AVCaptureDeviceInput?
    private var shot: Int64?
    private var result: Data?
    private var completion: ((BearyCameraPayload?) -> Void)?

    func start(flip: Bool, ready: @escaping (Bool, Bool) -> Void) {
        queue.async { [self] in
            let position: AVCaptureDevice.Position = flip
                ? (input?.device.position == .front ? .back : .front) : (input?.device.position ?? .back)
            session.beginConfiguration()
            session.sessionPreset = .photo
            if input == nil || flip,
               let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: position)
                ?? (input == nil ? AVCaptureDevice.default(for: .video) : nil),
               let next = try? AVCaptureDeviceInput(device: device) {
                let old = input
                if let old { session.removeInput(old) }
                input = nil
                if session.canAddInput(next) {
                    session.addInput(next)
                    input = next
                } else if let old, session.canAddInput(old) {
                    session.addInput(old)
                    input = old
                }
            }
            if session.outputs.isEmpty && session.canAddOutput(output) { session.addOutput(output) }
            session.commitConfiguration()
            if input != nil && !session.outputs.isEmpty && !session.isRunning { session.startRunning() }
            let live = session.isRunning && input != nil && output.connection(with: .video) != nil
            let other: AVCaptureDevice.Position = input?.device.position == .front ? .back : .front
            let swap = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: other) != nil
            DispatchQueue.main.async { ready(live, swap) }
        }
    }

    func stop() {
        queue.async { [self] in
            completion = nil
            shot = nil
            result = nil
            if session.isRunning { session.stopRunning() }
        }
    }

    func zoom(_ factor: CGFloat, applied: @escaping (CGFloat) -> Void) {
        queue.async { [self] in
            guard let lens = input?.device, (try? lens.lockForConfiguration()) != nil else { return }
            lens.videoZoomFactor = min(max(factor, lens.minAvailableVideoZoomFactor), lens.maxAvailableVideoZoomFactor)
            let value = lens.videoZoomFactor
            lens.unlockForConfiguration()
            DispatchQueue.main.async { applied(value) }
        }
    }

    func focus(_ point: CGPoint) {
        queue.async { [self] in
            guard let lens = input?.device, lens.isFocusPointOfInterestSupported,
                  lens.isFocusModeSupported(.autoFocus), (try? lens.lockForConfiguration()) != nil else { return }
            defer { lens.unlockForConfiguration() }
            lens.focusPointOfInterest = point
            lens.focusMode = .autoFocus
        }
    }

    func capture(angle: CGFloat, then: @escaping (BearyCameraPayload?) -> Void) {
        queue.async { [self] in
            let codec: AVVideoCodecType = output.availablePhotoCodecTypes.contains(.hevc) ? .hevc : .jpeg
            guard shot == nil, session.isRunning, let link = output.connection(with: .video),
                  link.isActive, output.availablePhotoCodecTypes.contains(codec),
                  link.isVideoRotationAngleSupported(angle) else {
                DispatchQueue.main.async { then(nil) }
                return
            }
            link.videoRotationAngle = angle
            let settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: codec])
            shot = settings.uniqueID
            completion = then
            output.capturePhoto(with: settings, delegate: self)
        }
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        queue.async { [self] in
            guard photo.resolvedSettings.uniqueID == shot, error == nil else { return }
            result = photo.fileDataRepresentation()
        }
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings,
                     error: Error?) {
        queue.async { [self] in
            guard resolvedSettings.uniqueID == shot, let callback = completion else { return }
            shot = nil
            completion = nil
            let value = error == nil ? result.flatMap(BearyCameraPayload.prepare) : nil
            result = nil
            if value != nil { session.stopRunning() }
            DispatchQueue.main.async { callback(value) }
        }
    }
}

final class BearyLightCamera: UIViewController {
    var valid: () -> Bool = { false }
    var onFinish: ((BearyLightCamera, BearyCameraPayload?) -> Void)?
    private let engine = LightSession()
    private let paper = UIImageView()
    private let preview = AVCaptureVideoPreviewLayer()
    private let close = BearyGlassButton.navCircle(type: .system)
    private let flip = UIButton(type: .system)
    private let zoom = UIButton(type: .system)
    private let shutter = UIButton(type: .system)
    private let again = UIButton(type: .system)
    private let crop = UIButton(type: .system)
    private let insert = UIButton(type: .system)
    private let spinner = UIActivityIndicatorView(style: .medium)
    private var pending = BearyCameraReview()
    private var photo: BearyCameraPayload? { pending.photo }
    private var handler: BearyMantisCropHandler?
    private var cropGeneration = 0
    private weak var scene: UIWindowScene?
    private var started = false
    private var busy = false
    private var angle: CGFloat {
        switch view.window?.windowScene?.interfaceOrientation {
        case .landscapeLeft: return 180
        case .landscapeRight: return 0
        case .portraitUpsideDown: return 270
        default: return 90
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor { $0.userInterfaceStyle == .dark ? .systemBackground :
            UIColor(red: 0.99, green: 0.98, blue: 0.95, alpha: 1) }
        paper.contentMode = .scaleAspectFit
        paper.layer.cornerRadius = BearyCorners.groupedCard
        paper.clipsToBounds = true
        paper.isUserInteractionEnabled = true
        view.addSubview(paper)
        preview.session = engine.session
        preview.videoGravity = .resizeAspect
        paper.layer.addSublayer(preview)
        paper.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(focus(_:))))
        let green = UIColor(red: 0.17, green: 0.36, blue: 0.29, alpha: 1)
        func button(_ control: UIButton, _ icon: UIImage?, _ label: String, _ action: Selector) {
            control.setImage(icon?.withRenderingMode(.alwaysTemplate), for: .normal)
            control.tintColor = .label
            control.accessibilityLabel = label
            control.addTarget(self, action: action, for: .touchUpInside)
            view.addSubview(control)
        }
        button(close, BearyIconImages.image(named: "icon_close", pointSize: 22),
               NSLocalizedString("common.cancel", comment: ""), #selector(cancel))
        button(flip, UIImage(systemName: "camera.rotate"), NSLocalizedString("composer.light.flip", comment: ""), #selector(swap))
        button(again, BearyIconImages.image(named: "icon_refresh", pointSize: 24),
               NSLocalizedString("composer.light.again", comment: ""), #selector(retake))
        button(crop, UIImage(systemName: "crop"), NSLocalizedString("composer.light.crop", comment: ""), #selector(edit))
        button(shutter, UIImage(systemName: "circle.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 50)),
               NSLocalizedString("composer.light.shoot", comment: ""), #selector(shoot))
        button(zoom, nil, "1×", #selector(changeZoom))
        zoom.tintColor = .white
        zoom.backgroundColor = UIColor.black.withAlphaComponent(0.55)
        shutter.tintColor = UIColor { $0.userInterfaceStyle == .dark ? .white : green }
        shutter.layer.borderWidth = 2
        let title = NSLocalizedString("composer.light.insert", comment: "")
        button(insert, nil, title, #selector(accept))
        var style = UIButton.Configuration.filled()
        style.title = title
        style.cornerStyle = .capsule
        style.baseForegroundColor = .white
        style.baseBackgroundColor = green
        insert.configuration = style
        view.addSubview(spinner)
        update(true)
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(suspendReview), name: UIApplication.willResignActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(sceneInactive(_:)), name: UIScene.willDeactivateNotification, object: nil)
        center.addObserver(self, selector: #selector(resumeReview), name: UIApplication.didBecomeActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(sceneActive(_:)), name: UIScene.didActivateNotification, object: nil)
        center.addObserver(self, selector: #selector(sceneInactive(_:)), name: UIScene.didEnterBackgroundNotification, object: nil)
        center.addObserver(self, selector: #selector(sceneEnded(_:)), name: UIScene.didDisconnectNotification, object: nil)
        center.addObserver(self, selector: #selector(cancel), name: BearyAppLockManager.didInstallLock, object: BearyAppLockManager.shared)
        for name in [AVCaptureSession.runtimeErrorNotification, AVCaptureSession.wasInterruptedNotification] {
            center.addObserver(self, selector: #selector(interrupted), name: name, object: engine.session)
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let area = view.safeAreaLayoutGuide.layoutFrame.insetBy(dx: 16, dy: 4)
        let bar = insert.sizeThatFits(CGSize(width: area.width - 56, height: 100))
        let height = max(44, bar.height)
        close.frame = CGRect(x: area.minX, y: area.minY, width: 44, height: 44)
        flip.frame = CGRect(x: area.maxX - 44, y: area.minY, width: 44, height: 44)
        let w = min(max(72, bar.width), area.width - 56)
        insert.frame = CGRect(x: area.maxX - w, y: area.minY, width: w, height: height)
        let space = max(1, area.height - height - 100)
        let ratio: CGFloat = angle == 90 || angle == 270 ? 0.75 : 4 / 3
        let width = min(area.width, space * ratio)
        paper.bounds = CGRect(x: 0, y: 0, width: width, height: width / ratio)
        paper.center = CGPoint(x: area.midX, y: area.minY + height + space / 2 + 8)
        zoom.frame = CGRect(x: area.midX - 22, y: paper.frame.maxY - 52, width: 44, height: 44)
        preview.frame = paper.bounds
        if let link = preview.connection, link.isVideoRotationAngleSupported(angle) { link.videoRotationAngle = angle }
        spinner.center = paper.center
        shutter.layer.borderColor = shutter.tintColor.cgColor
        let y = min(area.maxY - 36, paper.frame.maxY + 76)
        shutter.frame = CGRect(x: area.midX - 33, y: y - 33, width: 66, height: 66)
        zoom.layer.cornerRadius = zoom.bounds.height / 2
        shutter.layer.cornerRadius = shutter.bounds.height / 2
        again.frame = CGRect(x: area.minX, y: y - 22, width: 44, height: 44)
        crop.frame = CGRect(x: area.maxX - 44, y: y - 22, width: 44, height: 44)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed || presentingViewController == nil {
            engine.stop()
            onFinish = nil
            cropGeneration += 1
            handler = nil
            paper.image = nil
            pending = BearyCameraReview()
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if !started {
            scene = view.window?.windowScene
            started = true
            start(false)
        }
    }

    private func update(_ working: Bool) {
        busy = working
        if working { spinner.startAnimating() } else { spinner.stopAnimating() }
        paper.image = pending.visible?.preview
        preview.isHidden = photo != nil
        for control in [shutter, flip, zoom] { control.isHidden = photo != nil || working }
        for control in [again, crop, insert] { control.isHidden = photo == nil || working }
    }

    private func start(_ switching: Bool) {
        guard valid(), onFinish != nil else { cancel(); return }
        pending = BearyCameraReview()
        update(true)
        engine.start(flip: switching) { [weak self] live, swap in
            guard let self, self.onFinish != nil else { return }
            guard live, self.valid() else { self.unavailable(); return }
            self.update(false)
            self.flip.isHidden = !swap
            self.setZoom(1)
            self.view.setNeedsLayout()
        }
    }

    @objc private func focus(_ tap: UITapGestureRecognizer) {
        guard !busy, photo == nil, valid() else { return }
        engine.focus(preview.captureDevicePointConverted(fromLayerPoint: tap.location(in: paper)))
    }

    private func setZoom(_ value: CGFloat) {
        engine.zoom(value) { [weak self] factor in
            let label = Double(factor).formatted(.number.precision(.fractionLength(0...1))) + "×"
            self?.zoom.setTitle(label, for: .normal)
            self?.zoom.accessibilityLabel = label
            self?.zoom.isSelected = factor > 1
        }
    }

    @objc private func changeZoom() {
        if !busy, valid(), photo == nil { setZoom(zoom.isSelected ? 1 : 2) }
    }

    @objc private func swap() { if !busy, !pending.suspended { start(true) } }
    @objc private func retake() { if !busy, !pending.suspended { start(false) } }
    @objc private func accept() {
        guard !pending.suspended, scene?.activationState == .foregroundActive else { return }
        guard !busy, let photo = pending.visible, valid(), !BearyAppLockManager.shared.isLocked else {
            cancel(); return
        }
        finish(photo)
    }
    func invalidate() { cancel() }
    @objc private func cancel() { finish(nil) }
    @objc private func sceneInactive(_ note: Notification) {
        if let scene = note.object as? UIScene, scene === self.scene { suspendReview() }
    }

    // UIKit can send both application and scene notifications. Do not
    // consume the composer picker scope for a transient interruption.
    @objc private func suspendReview() {
        guard onFinish != nil else { return }
        let current = valid() && !BearyAppLockManager.shared.isLocked
        guard pending.suspend(valid: current) else { cancel(); return }
        // The lock snapshot shield is optional. Never depend on it to
        // obscure an in-progress crop. Retain the last completed photo,
        // not the temporary crop editor or any asynchronous crop result.
        cropGeneration += 1
        if let editor = presentedViewController {
            editor.viewIfLoaded?.isHidden = true
            handler = nil
            editor.dismiss(animated: false)
        }
        update(false)
        view.isUserInteractionEnabled = false
        view.accessibilityElementsHidden = true
    }

    @objc private func sceneActive(_ note: Notification) {
        if let scene = note.object as? UIScene, scene === self.scene { resumeReview() }
    }

    @objc private func resumeReview() {
        // SceneDelegate's lock transaction may be ordered after UIKit's
        // activation notification. Do not show pixels until that turn ends.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.pending.suspended, self.onFinish != nil,
                  self.scene?.activationState == .foregroundActive,
                  UIApplication.shared.applicationState == .active else { return }
            let authorized = self.valid() && !BearyAppLockManager.shared.isLocked
            guard self.pending.resume(authorized: authorized) else { self.cancel(); return }
            self.update(false)
            self.view.isUserInteractionEnabled = true
            self.view.accessibilityElementsHidden = false
        }
    }

    @objc private func sceneEnded(_ note: Notification) {
        if let scene = note.object as? UIScene, scene === self.scene { cancel() }
    }
    @objc nonisolated private func interrupted() {
        DispatchQueue.main.async { [weak self] in
            if self?.photo == nil { self?.unavailable() }
        }
    }

    private func unavailable() {
        guard onFinish != nil, presentedViewController == nil else { return }
        engine.stop()
        let alert = UIAlertController(title: NSLocalizedString("composer.light.offline", comment: ""), message: nil, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: NSLocalizedString("common.cancel", comment: ""), style: .cancel) { [weak self] _ in self?.cancel() })
        present(alert, animated: BearyMotion.animated(true))
    }

    private func finish(_ value: BearyCameraPayload?) {
        guard let callback = onFinish else { return }
        onFinish = nil
        engine.stop()
        cropGeneration += 1
        handler = nil
        presentedViewController?.viewIfLoaded?.isHidden = true
        paper.image = nil
        pending = BearyCameraReview()
        callback(self, value)
    }

    @objc private func shoot() {
        guard !busy, valid(), photo == nil else { return }
        update(true)
        BearyHaptics.press()
        engine.capture(angle: angle) { [weak self] value in self?.review(value) }
    }

    private func review(_ value: BearyCameraPayload?) {
        guard onFinish != nil, valid() else { cancel(); return }
        if let value { pending.receive(value) }
        update(false)
        guard !pending.suspended else { return }
        if value == nil {
            let alert = UIAlertController(title: NSLocalizedString("composer.light.error", comment: ""), message: nil, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: NSLocalizedString("common.cancel", comment: ""), style: .cancel))
            present(alert, animated: BearyMotion.animated(true))
        } else {
            UIAccessibility.post(notification: .screenChanged, argument: insert)
        }
    }

    @objc private func edit() {
        guard !busy, let photo = pending.visible, valid(), presentedViewController == nil else { return }
        update(true)
        cropGeneration += 1
        let generation = cropGeneration
        engine.queue.async { [weak self] in
            let image = UIImage(data: photo.data)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.cropGeneration == generation, self.onFinish != nil,
                      !self.pending.suspended else { return }
                guard self.valid(), !BearyAppLockManager.shared.isLocked else { self.cancel(); return }
                guard let image else { self.review(nil); return }
                self.update(false)
                let editor = BearyMantisCrop.makeFreeCropViewController(image: image)
                self.handler = BearyMantisCropHandler(onCrop: { [weak self] cropped in
                    guard let self, self.cropGeneration == generation, !self.pending.suspended,
                          self.onFinish != nil else { return }
                    guard self.valid(), !BearyAppLockManager.shared.isLocked else { self.cancel(); return }
                    self.update(true)
                    self.engine.queue.async { [weak self] in
                        let value = cropped.jpegData(compressionQuality: 0.95).flatMap(BearyCameraPayload.prepare)
                        DispatchQueue.main.async { [weak self] in
                            guard let self, self.cropGeneration == generation, !self.pending.suspended else { return }
                            self.review(value)
                        }
                    }
                }, onFinished: { [weak self] in
                    guard let self, self.cropGeneration == generation else { return }
                    self.handler = nil
                })
                editor.delegate = self.handler
                self.present(editor, animated: BearyMotion.animated(true))
            }
        }
    }
}
