import UIKit

/// 许愿墙发起表单（原生版，2026-12-08）：App 干净风——surface2 输入底＋圆角 12，
/// 不描边；网页版手绘波浪边框不做。行为与网页版 1:1：标题必填 1–100 字、说明可选
/// ≤2000 字、实时字数、超限标红、行内错误、取消／发布；输入框 maxlength 硬截断
///（网页版 input／textarea 的 maxlength 属性同款，粘贴超限直接截掉）。
final class BearyWishWallFormView: UIView {

    static let titleMaxLength = 100
    static let detailMaxLength = 2000

    /// 标题输入行高（搜索输入框 50 高同款口径）。
    private static let fieldHeight: CGFloat = 50
    /// 说明输入区最小高（网页版 textarea min-height 96 同款）。
    private static let detailMinHeight: CGFloat = 96

    var onCancel: (() -> Void)?
    var onSubmit: ((String, String) -> Void)?
    /// 错误提示显隐改变表单高时通知外层重测表头＋detent。
    var onHeightChange: (() -> Void)?

    private let titleLabel = UILabel()
    private let titleContainer = UIView()
    private let titleField = UITextField()
    private let titleCountLabel = UILabel()
    private let detailLabel = UILabel()
    private let detailContainer = UIView()
    private let detailTextView = UITextView()
    private let detailPlaceholderLabel = UILabel()
    private let detailCountLabel = UILabel()
    private let cancelButton = BearyButton(style: .secondaryOutline(.regular))
    private let submitButton = BearyButton(style: .primaryPill(.orange))
    private let errorLabel = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        buildViews()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    var titleText: String {
        titleField.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    var detailText: String {
        detailTextView.text ?? ""
    }

    func focusTitle() {
        titleField.becomeFirstResponder()
    }

    func reset() {
        titleField.text = ""
        detailTextView.text = ""
        detailPlaceholderLabel.isHidden = false
        updateCounts()
        hideError()
        setSubmitting(false)
    }

    func showError(_ message: String) {
        let wasHidden = errorLabel.isHidden
        errorLabel.text = message
        errorLabel.isHidden = false
        if wasHidden { onHeightChange?() }
        UIAccessibility.post(notification: .announcement, argument: message)
    }

    func hideError() {
        let wasHidden = errorLabel.isHidden
        errorLabel.isHidden = true
        errorLabel.text = nil
        if !wasHidden { onHeightChange?() }
    }

    func setSubmitting(_ submitting: Bool) {
        submitButton.isEnabled = !submitting
        submitButton.alpha = submitting ? 0.45 : 1
    }

    private func buildViews() {
        let stack = UIStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.spacing = BearySpace.sm
        addSubview(stack)

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = BearyDynamicType.sectionTitleFont()
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = BearyColors.ink
        let titleText = NSMutableAttributedString(
            string: NSLocalizedString("wishwall.wish_label", comment: ""),
            attributes: [.font: BearyDynamicType.sectionTitleFont(), .foregroundColor: BearyColors.ink]
        )
        titleText.append(NSAttributedString(
            string: " *",
            attributes: [.font: BearyDynamicType.sectionTitleFont(), .foregroundColor: BearyColors.deepOrangeText]
        ))
        titleLabel.attributedText = titleText
        stack.addArrangedSubview(titleLabel)

        titleContainer.translatesAutoresizingMaskIntoConstraints = false
        titleContainer.backgroundColor = BearyColors.surface2
        titleContainer.layer.cornerRadius = BearyCorners.single
        stack.addArrangedSubview(titleContainer)
        titleContainer.heightAnchor.constraint(greaterThanOrEqualToConstant: Self.fieldHeight).isActive = true

        BearyFormField.configure(
            titleField,
            placeholder: NSLocalizedString("wishwall.wish_placeholder", comment: ""),
            delegate: self
        )
        // 输入与占位走小号常规档 15（弹窗规范），覆盖工厂默认 16。
        titleField.font = BearyDynamicType.smallBodyFont()
        titleField.attributedPlaceholder = NSAttributedString(
            string: NSLocalizedString("wishwall.wish_placeholder", comment: ""),
            attributes: [.foregroundColor: BearyColors.gray, .font: BearyDynamicType.smallBodyFont()]
        )
        titleField.accessibilityLabel = NSLocalizedString("wishwall.wish_label", comment: "")
        titleField.returnKeyType = .next
        titleField.addTarget(self, action: #selector(titleChanged), for: .editingChanged)
        titleContainer.addSubview(titleField)
        NSLayoutConstraint.activate([
            titleField.leadingAnchor.constraint(equalTo: titleContainer.leadingAnchor, constant: BearySpace.md),
            titleField.trailingAnchor.constraint(equalTo: titleContainer.trailingAnchor, constant: -BearySpace.md),
            titleField.centerYAnchor.constraint(equalTo: titleContainer.centerYAnchor),
        ])

        titleCountLabel.translatesAutoresizingMaskIntoConstraints = false
        titleCountLabel.font = BearyDynamicType.numberFont()
        titleCountLabel.adjustsFontForContentSizeCategory = true
        titleCountLabel.textColor = BearyColors.gray
        titleCountLabel.textAlignment = .right
        stack.addArrangedSubview(titleCountLabel)

        detailLabel.translatesAutoresizingMaskIntoConstraints = false
        detailLabel.font = BearyDynamicType.sectionTitleFont()
        detailLabel.adjustsFontForContentSizeCategory = true
        detailLabel.textColor = BearyColors.ink
        detailLabel.text = NSLocalizedString("wishwall.detail_label", comment: "")
        stack.addArrangedSubview(detailLabel)

        detailContainer.translatesAutoresizingMaskIntoConstraints = false
        detailContainer.backgroundColor = BearyColors.surface2
        detailContainer.layer.cornerRadius = BearyCorners.single
        stack.addArrangedSubview(detailContainer)
        detailContainer.heightAnchor.constraint(greaterThanOrEqualToConstant: Self.detailMinHeight).isActive = true

        detailTextView.translatesAutoresizingMaskIntoConstraints = false
        detailTextView.font = BearyDynamicType.smallBodyFont()
        detailTextView.adjustsFontForContentSizeCategory = true
        detailTextView.textColor = BearyColors.ink
        detailTextView.backgroundColor = .clear
        detailTextView.textContainerInset = .zero
        detailTextView.textContainer.lineFragmentPadding = 0
        detailTextView.delegate = self
        detailTextView.accessibilityLabel = NSLocalizedString("wishwall.detail_label", comment: "")
        detailContainer.addSubview(detailTextView)

        detailPlaceholderLabel.translatesAutoresizingMaskIntoConstraints = false
        detailPlaceholderLabel.font = BearyDynamicType.smallBodyFont()
        detailPlaceholderLabel.isAccessibilityElement = false
        detailPlaceholderLabel.adjustsFontForContentSizeCategory = true
        detailPlaceholderLabel.textColor = BearyColors.gray
        detailPlaceholderLabel.text = NSLocalizedString("wishwall.detail_placeholder", comment: "")
        detailContainer.addSubview(detailPlaceholderLabel)

        NSLayoutConstraint.activate([
            detailTextView.topAnchor.constraint(equalTo: detailContainer.topAnchor, constant: BearySpace.md),
            detailTextView.leadingAnchor.constraint(equalTo: detailContainer.leadingAnchor, constant: BearySpace.md),
            detailTextView.trailingAnchor.constraint(equalTo: detailContainer.trailingAnchor, constant: -BearySpace.md),
            detailTextView.bottomAnchor.constraint(equalTo: detailContainer.bottomAnchor, constant: -BearySpace.md),

            detailPlaceholderLabel.topAnchor.constraint(equalTo: detailTextView.topAnchor),
            detailPlaceholderLabel.leadingAnchor.constraint(equalTo: detailTextView.leadingAnchor),
            detailPlaceholderLabel.trailingAnchor.constraint(equalTo: detailTextView.trailingAnchor),
        ])

        detailCountLabel.translatesAutoresizingMaskIntoConstraints = false
        detailCountLabel.font = BearyDynamicType.numberFont()
        detailCountLabel.adjustsFontForContentSizeCategory = true
        detailCountLabel.textColor = BearyColors.gray
        detailCountLabel.textAlignment = .right
        stack.addArrangedSubview(detailCountLabel)

        let buttonsRow = UIStackView()
        buttonsRow.translatesAutoresizingMaskIntoConstraints = false
        buttonsRow.axis = .horizontal
        buttonsRow.spacing = BearySpace.md
        buttonsRow.distribution = .fillEqually
        stack.addArrangedSubview(buttonsRow)

        cancelButton.translatesAutoresizingMaskIntoConstraints = false
        cancelButton.setTitle(NSLocalizedString("wishwall.cancel", comment: ""), for: .normal)
        cancelButton.heightAnchor.constraint(greaterThanOrEqualToConstant: BearyButtonStyle.secondaryOutline(.regular).height).isActive = true
        cancelButton.addTarget(self, action: #selector(cancelTapped), for: .touchUpInside)
        cancelButton.bearyAddPressFeedback()
        buttonsRow.addArrangedSubview(cancelButton)

        submitButton.translatesAutoresizingMaskIntoConstraints = false
        submitButton.setTitle(NSLocalizedString("wishwall.publish", comment: ""), for: .normal)
        submitButton.heightAnchor.constraint(greaterThanOrEqualToConstant: BearyButtonStyle.primaryPill(.orange).height).isActive = true
        submitButton.addTarget(self, action: #selector(submitTapped), for: .touchUpInside)
        submitButton.bearyAddPressFeedback()
        buttonsRow.addArrangedSubview(submitButton)

        errorLabel.translatesAutoresizingMaskIntoConstraints = false
        errorLabel.font = BearyDynamicType.secondaryFont()
        errorLabel.adjustsFontForContentSizeCategory = true
        errorLabel.textColor = BearyColors.destructiveText
        errorLabel.textAlignment = .center
        errorLabel.numberOfLines = 0
        errorLabel.isHidden = true
        stack.addArrangedSubview(errorLabel)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        updateCounts()
    }

    private func updateCounts() {
        let titleCount = titleField.text?.count ?? 0
        titleCountLabel.text = String(format: NSLocalizedString("wishwall.count_format", comment: ""), titleCount, Self.titleMaxLength)
        titleCountLabel.textColor = titleCount > Self.titleMaxLength ? BearyColors.destructiveText : BearyColors.gray
        let detailCount = detailTextView.text.count
        detailCountLabel.text = String(format: NSLocalizedString("wishwall.count_format", comment: ""), detailCount, Self.detailMaxLength)
        detailCountLabel.textColor = detailCount > Self.detailMaxLength ? BearyColors.destructiveText : BearyColors.gray
        detailPlaceholderLabel.isHidden = !detailTextView.text.isEmpty
    }

    @objc private func titleChanged() {
        updateCounts()
    }

    @objc private func cancelTapped() {
        onCancel?()
    }

    @objc private func submitTapped() {
        onSubmit?(titleText, detailText)
    }
}

extension BearyWishWallFormView: UITextFieldDelegate {
    func textField(_ textField: UITextField, shouldChangeCharactersIn range: NSRange, replacementString string: String) -> Bool {
        let current = textField.text ?? ""
        guard let swiftRange = Range(range, in: current) else { return true }
        let updated = current.replacingCharacters(in: swiftRange, with: string)
        if updated.count <= Self.titleMaxLength {
            return true
        }
        // 粘贴超限：截到上限（网页版 maxlength 同款），不直接拒掉整段粘贴。
        textField.text = String(updated.prefix(Self.titleMaxLength))
        updateCounts()
        return false
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        detailTextView.becomeFirstResponder()
        return false
    }
}

extension BearyWishWallFormView: UITextViewDelegate {
    func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
        let current = textView.text ?? ""
        guard let swiftRange = Range(range, in: current) else { return true }
        let updated = current.replacingCharacters(in: swiftRange, with: text)
        if updated.count <= Self.detailMaxLength {
            return true
        }
        textView.text = String(updated.prefix(Self.detailMaxLength))
        updateCounts()
        return false
    }

    func textViewDidChange(_ textView: UITextView) {
        updateCounts()
    }
}
