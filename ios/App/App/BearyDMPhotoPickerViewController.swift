import AVFoundation
import Photos
import UIKit

// ===== 私信图片选择器：带相机画面的系统 sheet（2026-11-27 Li 定，预览 v11）=====
// 点 + 弹出：左上角第一格是实时相机画面，其余格子是最近照片网格（3 列）；
// 点相机格调系统相机取景，拍完进预览（重拍／使用照片）；点照片选中后点发送发出。
// 只要照片：不带文件／位置／投票／音频／联系人。发图走私信现有发图路：
// 选图回原图数据（onPickImageData）、拍到的图回 UIImage（onPickImage）。
// 相机预览只在选择器打开时取景，关了就停（viewWillDisappear 停会）。
// 呈现走 BearySystemSheet（系统 sheet，抓手下滑／点外收起；按弹窗规矩不挂 ×）。
// 部署目标 iOS 16.0——只用闭包回调，不用 async/await，不用 if-let 简写。

enum BearyDMPhotoPicker {

    /// 从 presenter 弹出图片选择器；返回 sheet 实例（调用方弱持有）。
    @discardableResult
    static func show(from presenter: UIViewController, onPickImageData: @escaping (Data) -> Void, onPickImage: @escaping (UIImage) -> Void) -> BearyDMPhotoPickerViewController {
        let sheet = BearyDMPhotoPickerViewController(onPickImageData: onPickImageData, onPickImage: onPickImage)
        sheet.loadViewIfNeeded()
        sheet.containerHeight = presenter.view.bounds.height
        BearySystemSheet.present(sheet, from: presenter)
        return sheet
    }
}

final class BearyDMPhotoPickerViewController: UIViewController, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout, BearySystemSheetSizing, UIImagePickerControllerDelegate, UINavigationControllerDelegate {

    /// 最近照片取数上限（网格只翻最近的一批，不全库拉）。
    private static let fetchLimit = 100

    private let onPickImageData: (Data) -> Void
    private let onPickImage: (UIImage) -> Void

    /// 容器高（进场前取 presenter 高，落窗后由 viewDidLayoutSubviews 按 window 高刷新）：
    /// 76% 高度上限的计算基准（预览 v11 口径）。
    var containerHeight: CGFloat = 800

    private let titleLabel = UILabel()
    private let collectionView: UICollectionView
    private let sendBar = UIView()
    private let sendBarHairline = UIView()
    private let sendButton = UIButton(type: .custom)
    private var collectionHeightConstraint: NSLayoutConstraint?
    private var sendBarHeightConstraint: NSLayoutConstraint?
    private var lastLayoutWidth: CGFloat = 0
    private var lastLayoutContainerHeight: CGFloat = 0

    private var assets: [PHAsset] = []
    private var selectedAsset: PHAsset?

    /// 相机实时画面：会话只在选择器打开时跑，关了就停；系统相机弹出前先停，
    /// 相机收起后再起（同一时间只一个会话占相机）。
    private let captureSession = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "beary.dm.photoPicker.camera")
    private var previewLayer: AVCaptureVideoPreviewLayer?
    private let cameraPreviewView = BearyDMPhotoPickerPreviewView()
    private var cameraSessionConfigured = false
    private var cameraPreviewRunning = false

    init(onPickImageData: @escaping (Data) -> Void, onPickImage: @escaping (UIImage) -> Void) {
        self.onPickImageData = onPickImageData
        self.onPickImage = onPickImage
        let layout = UICollectionViewFlowLayout()
        layout.minimumInteritemSpacing = 2 // beary-lint: allow（预览 v11 网格 2pt 间隙）
        layout.minimumLineSpacing = 2 // beary-lint: allow（预览 v11 网格 2pt 间隙）
        collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        view.layer.cornerRadius = BearySheetChrome.topCornerRadius
        view.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        view.layer.masksToBounds = true

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.text = NSLocalizedString("dm.photo_picker.title", comment: "")
        titleLabel.font = BearyDynamicType.pageTitleFont()
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = BearyColors.ink
        view.addSubview(titleLabel)

        collectionView.translatesAutoresizingMaskIntoConstraints = false
        collectionView.backgroundColor = .clear
        // 滚动容器里的点按立即响应，不等滚动判定（广场／个人页同口径）。
        collectionView.delaysContentTouches = false
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.register(BearyDMPhotoPickerCameraCell.self, forCellWithReuseIdentifier: "bearyDMPhotoPickerCameraCell")
        collectionView.register(BearyDMPhotoPickerPhotoCell.self, forCellWithReuseIdentifier: "bearyDMPhotoPickerPhotoCell")
        view.addSubview(collectionView)

        sendBar.translatesAutoresizingMaskIntoConstraints = false
        sendBar.isHidden = true
        view.addSubview(sendBar)

        sendBarHairline.translatesAutoresizingMaskIntoConstraints = false
        sendBarHairline.backgroundColor = BearyColors.line
        sendBar.addSubview(sendBarHairline)

        sendButton.translatesAutoresizingMaskIntoConstraints = false
        sendButton.setTitle(NSLocalizedString("dm.photo_picker.send", comment: ""), for: .normal)
        sendButton.setTitleColor(.white, for: .normal)
        sendButton.titleLabel?.font = BearyDynamicType.buttonFont()
        sendButton.backgroundColor = BearyColors.orange
        sendButton.addTarget(self, action: #selector(sendTapped), for: .touchUpInside)
        sendButton.bearyAddPressFeedback()
        sendBar.addSubview(sendButton)

        let collectionHeight = collectionView.heightAnchor.constraint(equalToConstant: 400)
        collectionHeightConstraint = collectionHeight
        let sendBarHeight = sendBar.heightAnchor.constraint(equalToConstant: 0)
        sendBarHeightConstraint = sendBarHeight
        NSLayoutConstraint.activate([
            // 顶部留白与旧抓手区等高（抓手顶 10＋高 4＋标题间距 14）：系统抓手占顶区，标题位置不动。
            titleLabel.topAnchor.constraint(equalTo: view.topAnchor, constant: BearySheetChrome.grabberTop + BearySheetChrome.grabberHeight + 14),
            titleLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),

            collectionView.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: BearySpace.md),
            collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 2),
            collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -2),
            collectionHeight,
            collectionView.bottomAnchor.constraint(equalTo: sendBar.topAnchor),

            sendBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            sendBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            sendBar.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -BearySystemSheet.contentBottomPadding),
            sendBarHeight,

            sendBarHairline.topAnchor.constraint(equalTo: sendBar.topAnchor),
            sendBarHairline.leadingAnchor.constraint(equalTo: sendBar.leadingAnchor),
            sendBarHairline.trailingAnchor.constraint(equalTo: sendBar.trailingAnchor),
            sendBarHairline.heightAnchor.constraint(equalToConstant: 1.0 / UIScreen.main.scale),

            sendButton.trailingAnchor.constraint(equalTo: sendBar.trailingAnchor, constant: -BearySpace.lg),
            sendButton.centerYAnchor.constraint(equalTo: sendBar.centerYAnchor),
            sendButton.heightAnchor.constraint(equalToConstant: 36),
        ])

        requestAccessIfNeeded()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        startCameraPreview()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        stopCameraPreview()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if let windowHeight = view.window?.bounds.height, windowHeight > 0 {
            containerHeight = windowHeight
        }
        if sendButton.bounds.height > 0 {
            sendButton.layer.cornerRadius = sendButton.bounds.height / 2
        }
        let width = view.bounds.width
        let widthChanged = width > 0 && abs(width - lastLayoutWidth) > 0.5
        let heightChanged = abs(containerHeight - lastLayoutContainerHeight) > 0.5
        guard widthChanged || heightChanged else { return }
        lastLayoutWidth = width
        lastLayoutContainerHeight = containerHeight
        updatePreferredContentSize()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        // 系统字号档变化时行高需重算，只刷布局，
        // 不重建 cell、不改列数与顺序；深浅切换由各 cell 内部跟随。
        if previousTraitCollection?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory {
            collectionView.collectionViewLayout.invalidateLayout()
            updatePreferredContentSize()
        }
    }

    // MARK: - 权限与取数

    /// 相册／相机权限：未定过才弹系统框；已定直接按现状取数／取景。
    /// 相册拒了也不拦路：网格只剩相机格，相机照样能拍。
    private func requestAccessIfNeeded() {
        let photoStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if photoStatus == .notDetermined {
            PHPhotoLibrary.requestAuthorization(for: .readWrite) { [weak self] _ in
                DispatchQueue.main.async {
                    self?.fetchAssets()
                }
            }
        } else {
            fetchAssets()
        }
        if AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined {
            AVCaptureDevice.requestAccess(for: .video) { [weak self] _ in
                DispatchQueue.main.async {
                    self?.startCameraPreview()
                }
            }
        }
    }

    /// 最近照片：最新在前，只取图片（实况照片只取静态帧，同发送口径）。
    private func fetchAssets() {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard status == .authorized || status == .limited else {
            assets = []
            collectionView.reloadData()
            updatePreferredContentSize()
            return
        }
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.fetchLimit = Self.fetchLimit
        let result = PHAsset.fetchAssets(with: .image, options: options)
        var fetched: [PHAsset] = []
        result.enumerateObjects { asset, _, _ in
            fetched.append(asset)
        }
        assets = fetched
        collectionView.reloadData()
        updatePreferredContentSize()
    }

    // MARK: - 相机实时画面

    private func startCameraPreview() {
        guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized else { return }
        if !cameraSessionConfigured {
            configureCameraSession()
            return
        }
        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            if !self.captureSession.isRunning {
                self.captureSession.startRunning()
            }
            DispatchQueue.main.async {
                self.cameraPreviewRunning = true
                self.updateCameraCellPreviewState()
            }
        }
    }

    private func stopCameraPreview() {
        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            if self.captureSession.isRunning {
                self.captureSession.stopRunning()
            }
            DispatchQueue.main.async {
                self.cameraPreviewRunning = false
                self.updateCameraCellPreviewState()
            }
        }
    }

    private func configureCameraSession() {
        cameraSessionConfigured = true
        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized,
                  let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
                  let input = try? AVCaptureDeviceInput(device: device),
                  self.captureSession.canAddInput(input) else { return }
            self.captureSession.beginConfiguration()
            self.captureSession.sessionPreset = .vga640x480
            self.captureSession.addInput(input)
            self.captureSession.commitConfiguration()
            DispatchQueue.main.async {
                if self.previewLayer == nil {
                    let layer = AVCaptureVideoPreviewLayer(session: self.captureSession)
                    self.previewLayer = layer
                    self.cameraPreviewView.previewLayer = layer
                }
                self.startCameraPreview()
            }
        }
    }

    /// 取景跑起来后把相机格里的相机图标藏掉（画面盖住它）；没跑起来时图标留着。
    private func updateCameraCellPreviewState() {
        guard let cell = collectionView.cellForItem(at: IndexPath(item: 0, section: 0)) as? BearyDMPhotoPickerCameraCell else { return }
        cell.setPreviewActive(cameraPreviewRunning)
    }

    // MARK: - 网格

    /// 网格内容总高（行高＝格宽，方格；行距 2pt）。
    private func gridContentHeight(forWidth width: CGFloat) -> CGFloat {
        let itemCount = assets.count + 1
        let itemWidth = max(1, (width - 8) / 3)
        let rows = ceil(CGFloat(itemCount) / 3)
        guard rows > 0 else { return 0 }
        return rows * itemWidth + (rows - 1) * 2
    }

    /// 按当前宽度算内容高，推给系统 sheet 当 detent 高；宽／字号档／选中变化时跟帧补齐。
    /// 高 = 顶留白＋标题＋网格（不超 76% 容器高，预览 v11 口径）＋发送条＋底部留白；网格超高时内部滚动。
    /// extraBottomInset 只在进场前（未进窗口、安全区为 0）用调用方的安全区补齐。
    func updatePreferredContentSize(extraBottomInset: CGFloat = 0) {
        let width = view.bounds.width > 0 ? view.bounds.width : bearyFallbackWidth(for: view)
        let maxHeight = max(0, containerHeight * 0.76)
        let safeBottom = view.safeAreaInsets.bottom > 0 ? view.safeAreaInsets.bottom : extraBottomInset
        let bottomPad = safeBottom + BearySystemSheet.contentBottomPadding
        let titleHeight = titleLabel.intrinsicContentSize.height
        let topHeight = BearySheetChrome.grabberTop + BearySheetChrome.grabberHeight + 14 + titleHeight + 12
        let gridHeight = gridContentHeight(forWidth: width)
        let sendHeight: CGFloat = selectedAsset == nil ? 0 : 56
        let collectionHeight = min(gridHeight, max(0, maxHeight - topHeight - sendHeight - bottomPad))
        collectionHeightConstraint?.constant = collectionHeight
        sendBarHeightConstraint?.constant = sendHeight
        sendBar.isHidden = selectedAsset == nil
        let height = topHeight + collectionHeight + sendHeight + bottomPad
        let preferred = CGSize(width: width, height: height)
        if preferredContentSize != preferred {
            preferredContentSize = preferred
            BearySystemSheet.refreshDetentsIfNeeded(for: self)
        }
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        assets.count + 1
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        if indexPath.item == 0 {
            let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "bearyDMPhotoPickerCameraCell", for: indexPath) as! BearyDMPhotoPickerCameraCell
            cell.setPreviewView(cameraPreviewView)
            cell.setPreviewActive(cameraPreviewRunning)
            cell.accessibilityLabel = NSLocalizedString("dm.photo_picker.camera", comment: "")
            return cell
        }
        let asset = assets[indexPath.item - 1]
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "bearyDMPhotoPickerPhotoCell", for: indexPath) as! BearyDMPhotoPickerPhotoCell
        let itemWidth = max(1, (collectionView.bounds.width - 8) / 3)
        let scale = UIScreen.main.scale
        cell.configure(asset: asset, targetSize: CGSize(width: itemWidth * scale, height: itemWidth * scale), isChecked: selectedAsset?.localIdentifier == asset.localIdentifier)
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout, sizeForItemAt indexPath: IndexPath) -> CGSize {
        let itemWidth = max(1, (collectionView.bounds.width - 8) / 3)
        return CGSize(width: itemWidth, height: itemWidth)
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: false)
        if indexPath.item == 0 {
            openCamera()
            return
        }
        let asset = assets[indexPath.item - 1]
        if selectedAsset?.localIdentifier == asset.localIdentifier {
            setSelectedAsset(nil)
        } else {
            setSelectedAsset(asset)
        }
    }

    /// 单选：点已选中的再点一次即取消；发送条随选中显隐。
    private func setSelectedAsset(_ asset: PHAsset?) {
        let old = selectedAsset
        selectedAsset = asset
        var indexPaths: [IndexPath] = []
        if let old = old, let row = assets.firstIndex(where: { $0.localIdentifier == old.localIdentifier }) {
            indexPaths.append(IndexPath(item: row + 1, section: 0))
        }
        if let asset = asset, let row = assets.firstIndex(where: { $0.localIdentifier == asset.localIdentifier }) {
            indexPaths.append(IndexPath(item: row + 1, section: 0))
        }
        if !indexPaths.isEmpty {
            collectionView.reloadItems(at: indexPaths)
        }
        updatePreferredContentSize()
    }

    // MARK: - 发送选中照片

    /// 取选中图的原图数据，走私信现有发图入口（onPickImageData）；取不到才 toast，不收 sheet。
    @objc private func sendTapped() {
        guard let asset = selectedAsset else { return }
        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = true
        PHImageManager.default().requestImageDataAndOrientation(for: asset, options: options) { [weak self] data, _, _, _ in
            DispatchQueue.main.async {
                guard let self = self else { return }
                guard let data = data else {
                    BearyToast.show(in: self.view, message: NSLocalizedString("dm.image.send_failed", comment: ""))
                    return
                }
                let send = self.onPickImageData
                self.dismiss(animated: BearyMotion.animated(true)) {
                    send(data)
                }
            }
        }
    }

    // MARK: - 系统相机

    private func openCamera() {
        guard UIImagePickerController.isSourceTypeAvailable(.camera) else {
            BearyToast.show(in: view, message: NSLocalizedString("composer.video.no_camera", comment: ""))
            return
        }
        // 先把实时画面停干净再弹系统相机（同一时间只一个会话占相机；
        // 停是阻塞调用，走会话队列、停完再回主线程弹相机，不抢跑）。
        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            if self.captureSession.isRunning {
                self.captureSession.stopRunning()
            }
            DispatchQueue.main.async {
                self.cameraPreviewRunning = false
                self.updateCameraCellPreviewState()
                self.presentCameraPicker()
            }
        }
    }

    private func presentCameraPicker() {
        let camera = UIImagePickerController()
        camera.sourceType = .camera
        camera.allowsEditing = false
        camera.delegate = self
        present(camera, animated: BearyMotion.animated(true))
    }

    func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
        picker.dismiss(animated: BearyMotion.animated(true)) { [weak self] in
            self?.startCameraPreview()
        }
    }

    func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
        guard let image = info[.originalImage] as? UIImage else {
            picker.dismiss(animated: BearyMotion.animated(true)) { [weak self] in
                self?.startCameraPreview()
            }
            return
        }
        picker.dismiss(animated: BearyMotion.animated(true)) { [weak self] in
            guard let self = self else { return }
            self.presentPhotoPreview(image: image)
        }
    }

    /// 拍完进预览（全屏黑底）：重拍回系统相机，使用照片即发出去。
    private func presentPhotoPreview(image: UIImage) {
        let preview = BearyDMPhotoPreviewViewController(image: image)
        preview.modalPresentationStyle = .fullScreen
        preview.onRetake = { [weak self, weak preview] in
            preview?.dismiss(animated: BearyMotion.animated(true)) { [weak self] in
                self?.openCamera()
            }
        }
        preview.onUsePhoto = { [weak self] image in
            guard let self = self else { return }
            let send = self.onPickImage
            // 从聊天页起把整叠（预览＋选择器）一次收掉，再发图。
            self.presentingViewController?.dismiss(animated: BearyMotion.animated(true)) {
                send(image)
            }
        }
        present(preview, animated: BearyMotion.animated(true))
    }
}

// MARK: - 相机实时画面容器

/// 只管一件事：previewLayer 随自身 bounds 走（aspectFill 铺满格子）。
private final class BearyDMPhotoPickerPreviewView: UIView {

    var previewLayer: AVCaptureVideoPreviewLayer? {
        didSet {
            oldValue?.removeFromSuperlayer()
            if let layer = previewLayer {
                layer.videoGravity = .resizeAspectFill
                self.layer.addSublayer(layer)
                setNeedsLayout()
            }
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        previewLayer?.frame = bounds
    }
}

// MARK: - 相机格

private final class BearyDMPhotoPickerCameraCell: UICollectionViewCell {

    private let cameraIconView = UIImageView()
    private let tagContainer = UIView()
    private let tagLabel = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.backgroundColor = .black

        cameraIconView.translatesAutoresizingMaskIntoConstraints = false
        cameraIconView.image = BearyIconImages.image(named: "icon_camera", pointSize: 24)
        cameraIconView.tintColor = .white
        cameraIconView.contentMode = .scaleAspectFit
        contentView.addSubview(cameraIconView)

        tagLabel.translatesAutoresizingMaskIntoConstraints = false
        tagLabel.text = NSLocalizedString("dm.photo_picker.camera", comment: "")
        tagLabel.font = BearyDynamicType.captionFont()
        tagLabel.adjustsFontForContentSizeCategory = true
        tagLabel.textColor = .white
        tagContainer.translatesAutoresizingMaskIntoConstraints = false
        tagContainer.backgroundColor = UIColor.black.withAlphaComponent(0.45)
        tagContainer.addSubview(tagLabel)
        contentView.addSubview(tagContainer)

        NSLayoutConstraint.activate([
            cameraIconView.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            cameraIconView.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            cameraIconView.widthAnchor.constraint(equalToConstant: 24),
            cameraIconView.heightAnchor.constraint(equalToConstant: 24),

            tagContainer.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: BearySpace.sm),
            tagContainer.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -BearySpace.sm),

            tagLabel.topAnchor.constraint(equalTo: tagContainer.topAnchor, constant: BearySpace.xs),
            tagLabel.bottomAnchor.constraint(equalTo: tagContainer.bottomAnchor, constant: -BearySpace.xs),
            tagLabel.leadingAnchor.constraint(equalTo: tagContainer.leadingAnchor, constant: BearySpace.sm),
            tagLabel.trailingAnchor.constraint(equalTo: tagContainer.trailingAnchor, constant: -BearySpace.sm),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if tagContainer.bounds.height > 0 {
            tagContainer.layer.cornerRadius = tagContainer.bounds.height / 2
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        setPreviewActive(false)
    }

    /// 实时画面由 VC 持有、挂进本格；复用池与照片格分开，画面不会串到照片格里。
    func setPreviewView(_ view: BearyDMPhotoPickerPreviewView) {
        if view.superview != contentView {
            view.removeFromSuperview()
            view.translatesAutoresizingMaskIntoConstraints = false
            // 画面在最底层：图标与“相机”签在它上面。
            contentView.insertSubview(view, at: 0)
            NSLayoutConstraint.activate([
                view.topAnchor.constraint(equalTo: contentView.topAnchor),
                view.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
                view.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
                view.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            ])
        }
    }

    /// 取景跑起来后把相机图标藏掉（画面盖住它）；没跑起来时图标留着。
    func setPreviewActive(_ active: Bool) {
        cameraIconView.isHidden = active
    }
}

// MARK: - 照片格

private final class BearyDMPhotoPickerPhotoCell: UICollectionViewCell {

    private let imageView = UIImageView()
    private let checkView = UIView()
    private let checkImageView = UIImageView()
    private var requestID: PHImageRequestID = PHInvalidImageRequestID

    override init(frame: CGRect) {
        super.init(frame: frame)
        imageView.translatesAutoresizingMaskIntoConstraints = false
        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        contentView.addSubview(imageView)

        checkView.translatesAutoresizingMaskIntoConstraints = false
        checkView.layer.borderWidth = 2
        checkView.layer.borderColor = UIColor.white.cgColor
        checkView.backgroundColor = UIColor.black.withAlphaComponent(0.25)
        contentView.addSubview(checkView)

        checkImageView.translatesAutoresizingMaskIntoConstraints = false
        checkImageView.image = BearyIconImages.image(named: "icon_check", pointSize: 14)
        checkImageView.tintColor = .white
        checkImageView.contentMode = .scaleAspectFit
        checkImageView.isHidden = true
        checkView.addSubview(checkImageView)

        NSLayoutConstraint.activate([
            imageView.topAnchor.constraint(equalTo: contentView.topAnchor),
            imageView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            imageView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),

            checkView.topAnchor.constraint(equalTo: contentView.topAnchor, constant: BearySpace.sm),
            checkView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -BearySpace.sm),
            checkView.widthAnchor.constraint(equalToConstant: 24),
            checkView.heightAnchor.constraint(equalToConstant: 24),

            checkImageView.centerXAnchor.constraint(equalTo: checkView.centerXAnchor),
            checkImageView.centerYAnchor.constraint(equalTo: checkView.centerYAnchor),
            checkImageView.widthAnchor.constraint(equalToConstant: 14),
            checkImageView.heightAnchor.constraint(equalToConstant: 14),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // 24pt 圆圈：半高即正圆（与 BearyCorners.single 同值，走表达式不写字面量）。
        checkView.layer.cornerRadius = checkView.bounds.height / 2
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        if requestID != PHInvalidImageRequestID {
            PHImageManager.default().cancelImageRequest(requestID)
            requestID = PHInvalidImageRequestID
        }
        imageView.image = nil
        setChecked(false)
    }

    func setChecked(_ checked: Bool) {
        checkImageView.isHidden = !checked
        checkView.backgroundColor = checked ? BearyColors.orange : UIColor.black.withAlphaComponent(0.25)
        checkView.layer.borderColor = checked ? BearyColors.orange.cgColor : UIColor.white.cgColor
        accessibilityTraits = checked ? [.selected] : []
    }

    /// 读缩略图（iCloud 图也拉得到）；复用时取消旧请求，不串图。
    func configure(asset: PHAsset, targetSize: CGSize, isChecked: Bool) {
        setChecked(isChecked)
        accessibilityLabel = NSLocalizedString("dm.image.label", comment: "")
        let options = PHImageRequestOptions()
        options.deliveryMode = .opportunistic
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = true
        requestID = PHImageManager.default().requestImage(for: asset, targetSize: targetSize, contentMode: .aspectFill, options: options) { [weak self] image, _ in
            self?.imageView.image = image
        }
    }
}

// MARK: - 拍完预览

/// 拍完的全屏预览（黑底）：左下重拍、右下使用照片；不挂 ×，重拍即返回。
private final class BearyDMPhotoPreviewViewController: UIViewController {

    private let image: UIImage
    private let imageView = UIImageView()
    private let retakeButton = UIButton(type: .custom)
    private let useButton = UIButton(type: .custom)

    var onRetake: (() -> Void)?
    var onUsePhoto: ((UIImage) -> Void)?

    init(image: UIImage) {
        self.image = image
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black

        imageView.translatesAutoresizingMaskIntoConstraints = false
        imageView.image = image
        imageView.contentMode = .scaleAspectFit
        view.addSubview(imageView)

        retakeButton.translatesAutoresizingMaskIntoConstraints = false
        retakeButton.setTitle(NSLocalizedString("dm.photo_picker.retake", comment: ""), for: .normal)
        retakeButton.setTitleColor(.white, for: .normal)
        retakeButton.titleLabel?.font = BearyDynamicType.buttonFont()
        retakeButton.addTarget(self, action: #selector(retakeTapped), for: .touchUpInside)
        retakeButton.bearyAddPressFeedback()
        view.addSubview(retakeButton)

        useButton.translatesAutoresizingMaskIntoConstraints = false
        useButton.setTitle(NSLocalizedString("dm.photo_picker.use_photo", comment: ""), for: .normal)
        useButton.setTitleColor(.white, for: .normal)
        useButton.titleLabel?.font = BearyDynamicType.buttonFont()
        useButton.backgroundColor = BearyColors.orange
        useButton.contentEdgeInsets = UIEdgeInsets(top: 0, left: BearySpace.xl, bottom: 0, right: BearySpace.xl)
        useButton.addTarget(self, action: #selector(useTapped), for: .touchUpInside)
        useButton.bearyAddPressFeedback()
        view.addSubview(useButton)

        NSLayoutConstraint.activate([
            imageView.topAnchor.constraint(equalTo: view.topAnchor),
            imageView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            imageView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            retakeButton.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: BearySpace.xxl),
            retakeButton.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -BearySpace.lg),
            retakeButton.heightAnchor.constraint(equalToConstant: 44),

            useButton.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -BearySpace.xxl),
            useButton.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -BearySpace.lg),
            useButton.heightAnchor.constraint(equalToConstant: 44),
        ])
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if useButton.bounds.height > 0 {
            useButton.layer.cornerRadius = useButton.bounds.height / 2
        }
    }

    @objc private func retakeTapped() {
        onRetake?()
    }

    @objc private func useTapped() {
        onUsePhoto?(image)
    }
}
