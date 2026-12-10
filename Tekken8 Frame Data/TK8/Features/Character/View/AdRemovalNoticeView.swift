import UIKit

/// 광고 SDK 소재와 분리된 앱 소유의 안내 영역.
final class AdRemovalNoticeView: UIView {
    private let message = UILabel()
    private let price = UILabel()
    private let close = UIButton(type: .system)
    private let content = UIStackView()

    init(onLearnMore: @escaping () -> Void, onClose: @escaping () -> Void) {
        super.init(frame: .zero)
        accessibilityIdentifier = "ad_removal_notice"
        backgroundColor = .tkSurface
        clipsToBounds = true

        message.accessibilityIdentifier = "ad_removal_notice_message"
        message.isAccessibilityElement = true
        message.font = .preferredFont(forTextStyle: .subheadline)
        message.adjustsFontForContentSizeCategory = true
        message.numberOfLines = 0
        message.lineBreakMode = .byWordWrapping
        message.textColor = .tkPrimaryText
        price.accessibilityIdentifier = "ad_removal_notice_price"
        price.isAccessibilityElement = true
        price.font = .preferredFont(forTextStyle: .subheadline)
        price.adjustsFontForContentSizeCategory = true
        price.numberOfLines = 0
        price.lineBreakMode = .byWordWrapping
        price.textColor = .tkSecondaryText

        let learnMore = UIButton(type: .system)
        learnMore.setTitle("Learn more".localized(), for: .normal)
        learnMore.contentHorizontalAlignment = .leading
        learnMore.tintColor = .tkActionText
        learnMore.accessibilityIdentifier = "ad_removal_notice_learn_more"
        learnMore.accessibilityLabel = "Learn more".localized()
        learnMore.isAccessibilityElement = true
        learnMore.accessibilityTraits.insert(.button)
        learnMore.titleLabel?.font = .preferredFont(forTextStyle: .subheadline)
        learnMore.titleLabel?.adjustsFontForContentSizeCategory = true
        learnMore.titleLabel?.numberOfLines = 0
        learnMore.addAction(UIAction { _ in onLearnMore() }, for: .touchUpInside)

        close.setImage(UIImage(systemName: "xmark"), for: .normal)
        close.accessibilityIdentifier = "ad_removal_notice_close"
        close.isAccessibilityElement = true
        close.accessibilityTraits.insert(.button)
        close.tintColor = .tkSecondaryText
        close.addAction(UIAction { _ in onClose() }, for: .touchUpInside)

        let copy = UIStackView(arrangedSubviews: [message, price])
        copy.axis = .vertical
        copy.spacing = 4
        let actions = UIStackView(arrangedSubviews: [learnMore, close])
        actions.alignment = .center
        actions.spacing = 4
        content.addArrangedSubview(copy)
        content.addArrangedSubview(actions)
        content.spacing = 8
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        // A hidden arranged subview is constrained to zero height by UIStackView.
        // Let its bottom padding yield while hidden, without breaking button constraints.
        let bottom = content.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8)
        bottom.priority = UILayoutPriority(999)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            content.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            content.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8), bottom,
            learnMore.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            learnMore.widthAnchor.constraint(greaterThanOrEqualToConstant: 44),
            close.heightAnchor.constraint(equalToConstant: 44),
            close.widthAnchor.constraint(equalToConstant: 44)
        ])
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (self: AdRemovalNoticeView, _) in
            self.updateArrangement()
        }
        display(.general)
        updateArrangement()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        updateArrangement()
        super.layoutSubviews()
    }

    func display(_ notice: AdRemovalNoticeViewModel.Notice) {
        switch notice {
        case .general:
            message.text = "Upgrade to TK8 Pro for no ads and iCloud memo sync.".localized()
            message.font = .preferredFont(forTextStyle: .subheadline)
            price.isHidden = true
            close.accessibilityLabel = "Close".localized()
        case .priceReduction(let comparison):
            message.text = "TK8 Pro".localized()
            message.font = .preferredFont(forTextStyle: .headline)
            price.text = String(format: "%1$@ · %2$lld%% lower".localized(), comparison.currentDisplayPrice, Int64(comparison.percentLower))
            price.isHidden = false
            close.accessibilityLabel = "Close TK8 Pro price notice".localized()
        }
    }

    private func updateArrangement() {
        let vertical = traitCollection.preferredContentSizeCategory.isAccessibilityCategory || bounds.width < 350
        content.axis = vertical ? .vertical : .horizontal
        content.alignment = vertical ? .fill : .center
    }
}
