import UIKit

// O-2 拆分：翻页尾部格（自 BearyProfilePhotosViewController.swift 纯搬移，零行为变化）

/// 翻页尾部格（与本文件同文件，不新增文件）：失败态是整格重试入口，
/// 文案常驻直到成功或下次翻页，点按只走 VC 的 retryNextPage，不自动重拉；
/// 加载态复用共享脚部 BearyLoadMoreFooterView（广场同款三个跳动点）。
final class BearyProfilePhotosLoadMoreFooterCell: UICollectionViewCell {

    var onRetry: (() -> Void)?

    /// 加载中复用共享脚部（广场同款三点），不另写一套三点样式；
    /// 失败态仍用本格原有的重试按钮。
    private let loadingFooterView = BearyLoadMoreFooterView()

    private lazy var retryButton: UIButton = {
        let buttonValue = UIButton(type: .custom)
        buttonValue.translatesAutoresizingMaskIntoConstraints = false
        buttonValue.setTitle(NSLocalizedString("photowall.load_more_failed", comment: ""), for: .normal)
        // 失败钮色字与共用脚部 failed 态对齐（灰字＋buttonRegular），文案保留照片墙专属。
        buttonValue.setTitleColor(BearyColors.gray, for: .normal)
        buttonValue.titleLabel?.font = BearyDynamicType.buttonRegularFont()
        buttonValue.titleLabel?.adjustsFontForContentSizeCategory = true
        buttonValue.accessibilityLabel = NSLocalizedString("profile.more_photos_load_failed_accessibility", comment: "")
        buttonValue.addTarget(self, action: #selector(retryButtonTapped), for: .touchUpInside)
        buttonValue.bearyAddPressFeedback()
        return buttonValue
    }()

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.addSubview(retryButton)
        contentView.addSubview(loadingFooterView)
        loadingFooterView.translatesAutoresizingMaskIntoConstraints = false
        loadingFooterView.onRetry = { [weak self] in self?.onRetry?() }
        loadingFooterView.isHidden = true
        NSLayoutConstraint.activate([
            loadingFooterView.topAnchor.constraint(equalTo: contentView.topAnchor),
            loadingFooterView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            loadingFooterView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            loadingFooterView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            retryButton.topAnchor.constraint(equalTo: contentView.topAnchor),
            retryButton.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            retryButton.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            retryButton.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) {
        return nil
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        onRetry = nil
        loadingFooterView.setState(.hidden)
        loadingFooterView.isHidden = true
        retryButton.isHidden = false
    }

    /// 加载态亮共享脚部的三个跳动点，失败态回到本格重试按钮。
    func configure(isLoading: Bool) {
        if isLoading {
            retryButton.isHidden = true
            loadingFooterView.isHidden = false
            loadingFooterView.setState(.loading)
        } else {
            loadingFooterView.setState(.hidden)
            loadingFooterView.isHidden = true
            retryButton.isHidden = false
        }
    }

    @objc private func retryButtonTapped() {
        onRetry?()
    }
}

/// 照片墙到底结束标记（与时间线／搜索／地图共用脚部 .end 同款小物件）：
/// 走集合视图 supplementary footer，不新增节，翻页批量更新的节计数不动。
final class BearyProfilePhotosEndFooterView: UICollectionReusableView {
    private let footerView = BearyLoadMoreFooterView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        footerView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(footerView)
        NSLayoutConstraint.activate([
            footerView.topAnchor.constraint(equalTo: topAnchor),
            footerView.leadingAnchor.constraint(equalTo: leadingAnchor),
            footerView.trailingAnchor.constraint(equalTo: trailingAnchor),
            footerView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) {
        return nil
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        footerView.setState(.hidden)
    }

    func configureEnd() {
        footerView.setState(.end)
    }
}
