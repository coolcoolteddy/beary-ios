import UIKit

/// Only years backed by this calendar day are offered. The original all-years list stays below.
final class BearyReviewYearTabs: UIScrollView {
    private let row = UIStackView()
    private var years: [Int] = []
    private var selected: Int?
    var onChoose: ((Int) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        showsHorizontalScrollIndicator = false
        alwaysBounceHorizontal = false
        row.spacing = BearySpace.md
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: contentLayoutGuide.topAnchor),
            row.bottomAnchor.constraint(equalTo: contentLayoutGuide.bottomAnchor),
            row.leadingAnchor.constraint(equalTo: contentLayoutGuide.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: contentLayoutGuide.trailingAnchor),
            row.heightAnchor.constraint(equalTo: frameLayoutGuide.heightAnchor).bearyPriority998(),
        ])
        isHidden = true
    }
    required init?(coder: NSCoder) { nil }
    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: max(44, BearyDynamicType.secondaryFont().lineHeight + BearySpace.lg))
    }

    func set(years values: [Int], selected value: Int?) {
        invalidateIntrinsicContentSize()
        isHidden = values.count < 2
        if years != values {
            years = values
            for previous in row.arrangedSubviews { previous.removeFromSuperview() }
            for year in years {
                let button = BearyHit44Button(type: .custom)
                button.tag = year
                button.titleLabel?.font = BearyDynamicType.secondaryFont()
                button.titleLabel?.adjustsFontForContentSizeCategory = true
                button.setTitle(String(year), for: .normal)
                button.setTitleColor(BearyColors.gray, for: .normal)
                button.setTitleColor(BearyColors.ink, for: .selected)
                button.accessibilityLabel = String(format: NSLocalizedString("profile.year_label", comment: ""), year)
                button.addTarget(self, action: #selector(pick(_:)), for: .touchUpInside)
                button.widthAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
                let line = ReviewYearUnderline()
                line.translatesAutoresizingMaskIntoConstraints = false
                line.isUserInteractionEnabled = false
                line.backgroundColor = .clear
                button.addSubview(line)
                NSLayoutConstraint.activate([
                    line.bottomAnchor.constraint(equalTo: button.bottomAnchor),
                    line.leadingAnchor.constraint(equalTo: button.leadingAnchor),
                    line.trailingAnchor.constraint(equalTo: button.trailingAnchor),
                    line.heightAnchor.constraint(equalToConstant: BearySpace.sm),
                ])
                row.addArrangedSubview(button)
            }
        }
        selected = value
        for case let button as UIButton in row.arrangedSubviews {
            button.isSelected = button.tag == selected
            button.accessibilityTraits = button.isSelected ? [.button, .selected] : .button
            button.subviews.first(where: { $0 is ReviewYearUnderline })?.isHidden = !button.isSelected
        }
    }

    func move(by offset: Int) {
        guard let selected, let position = years.firstIndex(of: selected),
              years.indices.contains(position + offset) else { return }
        onChoose?(years[position + offset])
        layoutIfNeeded()
        if let next = row.arrangedSubviews.first(where: { $0.tag == self.selected }) {
            scrollRectToVisible(next.convert(next.bounds, to: self), animated: BearyMotion.animated(true))
        }
    }

    @objc private func pick(_ sender: UIButton) {
        guard years.contains(sender.tag), sender.tag != selected else { return }
        onChoose?(sender.tag)
    }
}

final class ReviewYearUnderline: UIView {
    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        let w = bounds.width
        BearyReviewInk.write([[1, 5, 1], [w * 0.3, 3, 2.8], [w * 0.68, 2, 3], [w - 2, 3, 1]],
                             color: BearyColors.orange, in: context)
    }
}
