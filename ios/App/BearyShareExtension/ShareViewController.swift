import ImageIO
import UIKit
import UniformTypeIdentifiers

// ===== 分享扩展（2026-12-22 第一批 1/3）=====
// 从其他 App 分享文字／链接／照片进来，预览本次内容、点保存
// 入捕捉队列（App Group），主 App 打开／回前台后预填进
// 编辑器确认保存（分享扩展官方不支持打开宿主 App，不走
// 非官方跳转）。扩展不联网、不读账号与日记库，预览只显本次分享件
// 本身——暗格／上锁内容物理上进不了这里。保存失败（队列满／
// 照片超限／读不到）留页报错，不假成功、不静默丢。

// 仅本文件的界面文案跟随 App，沿用 Widget 的共享选择和目录回退。
private func NSLocalizedString(_ key: String, comment _: String) -> String {
    let defaults = UserDefaults(suiteName: BearyLanguageResolver.appGroupID)
    return BearyLanguageResolver.mainCatalogs.localizedString(
        forKey: key, table: nil, selection: BearyLanguageResolver.selection(defaults: defaults))
}

final class ShareViewController: UIViewController {

    private enum Payload {
        case text(String)
        case url(URL, title: String?)
        case image(Data, fileExtension: String)
    }

    private var payload: Payload?
    private var isSaving = false

    private let titleLabel = UILabel()
    private let previewLabel = UILabel()
    private let previewImageView = UIImageView()
    private let captionField = UITextField()
    private let statusLabel = UILabel()
    private let cancelButton = UIButton(type: .system)
    private let saveButton = UIButton(type: .system)
    private let spinner = UIActivityIndicatorView(style: .medium)

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = BearyColors.sheetBackground
        build()
        loadPayload()
    }

    private func build() {
        titleLabel.font = UIFont.preferredFont(forTextStyle: .subheadline)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = BearyColors.gray
        titleLabel.numberOfLines = 0
        titleLabel.text = NSLocalizedString("capture.share.title", comment: "")
        titleLabel.accessibilityTraits.insert(.header)

        previewLabel.font = UIFont.preferredFont(forTextStyle: .body)
        previewLabel.adjustsFontForContentSizeCategory = true
        previewLabel.textColor = BearyColors.ink
        previewLabel.numberOfLines = 6

        previewImageView.contentMode = .scaleAspectFill
        previewImageView.clipsToBounds = true
        previewImageView.layer.cornerRadius = BearyCorners.groupedCard
        previewImageView.backgroundColor = BearyColors.surface1
        previewImageView.isHidden = true
        previewImageView.isAccessibilityElement = true
        previewImageView.accessibilityLabel =
            NSLocalizedString("capture.mode.photo", comment: "")

        captionField.font = UIFont.preferredFont(forTextStyle: .body)
        captionField.adjustsFontForContentSizeCategory = true
        captionField.textColor = BearyColors.ink
        captionField.placeholder =
            NSLocalizedString("capture.share.caption", comment: "")
        captionField.backgroundColor = BearyColors.surface1
        captionField.layer.cornerRadius = BearyCorners.single
        captionField.isHidden = true

        statusLabel.font = UIFont.preferredFont(forTextStyle: .footnote)
        statusLabel.adjustsFontForContentSizeCategory = true
        statusLabel.textColor = BearyColors.gray
        statusLabel.numberOfLines = 0
        statusLabel.isHidden = true

        cancelButton.setTitle(NSLocalizedString("common.cancel", comment: ""),
                              for: .normal)
        cancelButton.titleLabel?.font = UIFont.preferredFont(forTextStyle: .body)
        cancelButton.titleLabel?.adjustsFontForContentSizeCategory = true
        cancelButton.setTitleColor(BearyColors.ink, for: .normal)
        cancelButton.addTarget(self, action: #selector(cancelTapped),
                               for: .touchUpInside)

        saveButton.setTitle(NSLocalizedString("capture.share.save", comment: ""),
                            for: .normal)
        saveButton.titleLabel?.font = UIFont.preferredFont(forTextStyle: .headline)
        saveButton.titleLabel?.adjustsFontForContentSizeCategory = true
        saveButton.setTitleColor(BearyColors.onBrand, for: .normal)
        saveButton.backgroundColor = BearyColors.orange
        saveButton.layer.cornerRadius = BearyCorners.single
        saveButton.isEnabled = false
        saveButton.alpha = 0.35
        saveButton.addTarget(self, action: #selector(saveTapped),
                             for: .touchUpInside)

        let actionRow = UIStackView(arrangedSubviews: [cancelButton, saveButton])
        actionRow.axis = .horizontal
        actionRow.spacing = 12
        actionRow.distribution = .fillEqually

        let stack = UIStackView(arrangedSubviews: [
            titleLabel, previewImageView, previewLabel,
            captionField, statusLabel, actionRow,
        ])
        stack.axis = .vertical
        stack.spacing = 16
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        spinner.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(spinner)

        for subview in stack.arrangedSubviews {
            subview.translatesAutoresizingMaskIntoConstraints = false
        }
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(
                equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 24),
            stack.leadingAnchor.constraint(
                equalTo: view.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(
                equalTo: view.trailingAnchor, constant: -24),
            stack.bottomAnchor.constraint(
                lessThanOrEqualTo: view.safeAreaLayoutGuide.bottomAnchor,
                constant: -16),
            previewImageView.heightAnchor.constraint(equalToConstant: 220),
            captionField.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            cancelButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 48),
            saveButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 48),
            spinner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: view.centerYAnchor),
        ])
    }

    // MARK: - 读取分享件

    private func loadPayload() {
        spinner.startAnimating()
        let providers = (extensionContext?.inputItems as? [NSExtensionItem])?
            .flatMap { $0.attachments ?? [] } ?? []
        // 照片优先于链接、链接优先于文字（分享网页常同时带标题
        // 文字与 URL，认 URL 不把标题当正文重复存）。
        if let provider = providers.first(where: {
            $0.hasItemConformingToTypeIdentifier(UTType.image.identifier)
        }) {
            loadImage(provider)
        } else if let provider = providers.first(where: {
            $0.hasItemConformingToTypeIdentifier(UTType.url.identifier)
        }) {
            loadURL(provider)
        } else if let provider = providers.first(where: {
            $0.hasItemConformingToTypeIdentifier(UTType.plainText.identifier)
        }) {
            loadText(provider)
        } else {
            finishLoading(payload: nil)
        }
    }

    private func loadImage(_ provider: NSItemProvider) {
        provider.loadDataRepresentation(
            forTypeIdentifier: UTType.image.identifier) { [weak self] data, _ in
            DispatchQueue.main.async {
                guard let self = self else { return }
                if let data, data.count > BearyCaptureQueue.maxImageBytes {
                    self.finishLoading(payload: nil, issue: NSLocalizedString("capture.share.image_large", comment: ""))
                    return
                }
                guard let data = data, !data.isEmpty,
                      Self.previewImage(from: data) != nil else {
                    self.finishLoading(payload: nil)
                    return
                }
                let ext = provider.registeredTypeIdentifiers
                    .compactMap { UTType($0)?.preferredFilenameExtension }
                    .first ?? "jpg"
                self.finishLoading(payload: .image(data, fileExtension: ext))
            }
        }
    }

    private func loadURL(_ provider: NSItemProvider) {
        provider.loadItem(forTypeIdentifier: UTType.url.identifier,
                          options: nil) { [weak self] item, _ in
            DispatchQueue.main.async {
                guard let self = self else { return }
                let url = item as? URL
                    ?? (item as? String).flatMap { URL(string: $0) }
                guard let url = url,
                      url.scheme == "http" || url.scheme == "https" else {
                    self.finishLoading(payload: nil)
                    return
                }
                let title = (self.extensionContext?.inputItems
                    as? [NSExtensionItem])?.first?.attributedTitle?.string
                self.finishLoading(payload: .url(url, title: title))
            }
        }
    }

    private func loadText(_ provider: NSItemProvider) {
        provider.loadItem(forTypeIdentifier: UTType.plainText.identifier,
                          options: nil) { [weak self] item, _ in
            DispatchQueue.main.async {
                guard let self = self else { return }
                let text = (item as? String)
                    ?? (item as? NSAttributedString)?.string
                guard let text else {
                    self.finishLoading(payload: nil)
                    return
                }
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else {
                    self.finishLoading(payload: nil)
                    return
                }
                guard trimmed.count <= BearyCaptureQueue.maxTextCount else {
                    self.finishLoading(payload: nil, issue: NSLocalizedString("capture.text.too_long", comment: ""))
                    return
                }
                self.finishLoading(payload: .text(text))
            }
        }
    }

    private func finishLoading(payload: Payload?, issue: String? = nil) {
        spinner.stopAnimating()
        self.payload = payload
        switch payload {
        case .text(let text):
            previewLabel.text = text
            previewLabel.isHidden = false
        case .url(let url, let title):
            previewLabel.text = [title, url.absoluteString]
                .compactMap { $0 }.filter { !$0.isEmpty }
                .joined(separator: "\n")
            previewLabel.isHidden = false
        case .image(let data, _):
            previewImageView.image = Self.previewImage(from: data) // ImageIO 下采样，不全尺寸解码
            previewImageView.isHidden = false
            previewLabel.isHidden = true
            captionField.isHidden = false
        case nil:
            previewLabel.isHidden = true
            showStatus(issue ?? NSLocalizedString("capture.share.unsupported", comment: ""))
        }
        saveButton.isEnabled = payload != nil
        saveButton.alpha = payload != nil ? 1 : 0.35
    }

    // MARK: - 保存／取消

    @objc private func saveTapped() {
        guard !isSaving, let payload = payload else { return }
        isSaving = true
        saveButton.isEnabled = false
        let saved: Bool
        switch payload {
        case .text(let text):
            saved = BearyCaptureQueue.enqueueText(text, source: "share") != nil
        case .url(let url, let title):
            saved = BearyCaptureQueue.enqueueURL(
                url, title: title, source: "share") != nil
        case .image(let data, let ext):
            saved = BearyCaptureQueue.enqueueImage(
                data: data, fileExtension: ext,
                caption: captionField.text, source: "share") != nil
        }
        if saved {
            // 唤醒已在跑的宿主 App 即时预填；未在跑时靠下次
            // 打开／回前台排空（标记过期也不丢队列件）。
            BearyCaptureRequest.mark(.prefill)
            extensionContext?.completeRequest(returningItems: nil)
        } else {
            isSaving = false
            saveButton.isEnabled = true
            showStatus(NSLocalizedString("capture.share.failed", comment: ""))
        }
    }

    @objc private func cancelTapped() {
        extensionContext?.cancelRequest(
            withError: NSError(domain: NSCocoaErrorDomain,
                               code: NSUserCancelledError))
    }

    private static func previewImage(from data: Data) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil)
        else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 720,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(
            source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: cgImage)
    }

    private func showStatus(_ text: String) {
        statusLabel.text = text
        statusLabel.isHidden = false
        UIAccessibility.post(notification: .announcement, argument: text)
    }
}
