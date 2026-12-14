//
//  MemoCollectionViewCell.swift
//  TK8
//

import Combine
import Foundation
import UIKit

final class MemoCollectionViewCell: UICollectionViewListCell, ReuseIdentifiable {

    // MARK: Regarding editing

    private(set) var isEditingMode = false
    private let checkmarkContainer: UIView = {
        let view = UIView()
        view.clipsToBounds = true
        return view
    }()
    private let checkmarkImage: UIImageView = {
        let config = UIImage.SymbolConfiguration(pointSize: 22, weight: .medium)
        let image = UIImage(systemName: "circle", withConfiguration: config)
        let view = UIImageView(image: image)
        view.tintColor = UIColor.tkSecondaryText
        view.contentMode = .center
        return view
    }()

    // MARK: SubViews
    private let wrapperView = UIView()

    private let iconView: UIImageView = {
        let view = UIImageView()
        view.contentMode = .scaleAspectFill
        view.clipsToBounds = true
        view.layer.cornerRadius = 12
        view.backgroundColor = UIColor.tkMutedSurface
        return view
    }()
    private let contentStackView: UIStackView = {
        let stackView = UIStackView()
        stackView.axis = .vertical
        stackView.spacing = 3
        return stackView
    }()
    private let headerStackView: UIStackView = {
        let stackView = UIStackView()
        stackView.axis = .horizontal
        stackView.alignment = .firstBaseline
        stackView.spacing = 8
        return stackView
    }()
    private let title: UILabel = {
        let label = UILabel()
        label.font = UIFontMetrics(forTextStyle: .headline).scaledFont(for: .systemFont(ofSize: 16, weight: .semibold))
        label.adjustsFontForContentSizeCategory = true
        label.textColor = .tkPrimaryText
        return label
    }()
    private let body: UILabel = {
        let label = UILabel()
        label.numberOfLines = 1
        label.font = UIFontMetrics(forTextStyle: .footnote).scaledFont(for: .systemFont(ofSize: 13))
        label.adjustsFontForContentSizeCategory = true
        label.textColor = UIColor.tkSecondaryText
        return label
    }()
    private let updatedAt: UILabel = {
        let label = UILabel()
        label.font = UIFontMetrics(forTextStyle: .caption2).scaledFont(for: .systemFont(ofSize: 11))
        label.adjustsFontForContentSizeCategory = true
        label.textColor = UIColor.tkSecondaryText
        label.setContentHuggingPriority(.required, for: .horizontal)
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        return label
    }()

    private var checkmarkWidthConstraint: NSLayoutConstraint!

    override var isSelected: Bool {
        didSet {
            guard isEditingMode else { return }
            updateCheckmarkAppearance(animated: true)
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)

        setupSubViews()
        setupSubViewLayouts()
        setupStyles()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: MemoCollectionViewCell, _) in
            self.updateCheckmarkAppearance(animated: false)
        }
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    func configure(memo: Memo, image: UIImage?) {
        iconView.image = image ?? UIImage(named: "mokujin")
        title.text = memo.title
        body.text = memo.rawBody
        updatedAt.text = memo.updatedAt.formatted(date: .abbreviated, time: .omitted)
    }

    func setEditing(_ editing: Bool, animated: Bool) {
        guard isEditingMode != editing else { return }
        isEditingMode = editing

        if editing {
            let config = UIImage.SymbolConfiguration(pointSize: 22, weight: .medium)
            self.checkmarkImage.image = UIImage(systemName: "circle", withConfiguration: config)
            self.checkmarkImage.tintColor = UIColor.tkSecondaryText
        }

        let actions = {
            self.checkmarkWidthConstraint.constant = editing ? 34 : 0
            self.contentView.layoutIfNeeded()
        }

        if animated {
            UIView.animate(withDuration: 0.3, delay: 0, options: .curveEaseOut, animations: actions)
        } else {
            actions()
        }

        if !editing {
            updateCheckmarkAppearance(animated: false)
        }
    }

    private func updateCheckmarkAppearance(animated: Bool) {
        let config = UIImage.SymbolConfiguration(pointSize: 22, weight: .medium)

        let actions = {
            if self.isEditingMode && self.isSelected {
                self.checkmarkImage.image = UIImage(systemName: "checkmark.circle.fill", withConfiguration: config)
                self.checkmarkImage.tintColor = UIColor.tkPositive
                // 셀 tint
                self.contentView.backgroundColor = UIColor.tkPositive.withAlphaComponent(0.12)
                self.contentView.layer.borderColor = UIColor.tkPositive.withAlphaComponent(0.25).resolvedColor(with: self.traitCollection).cgColor
            } else {
                // 빈 원
                self.checkmarkImage.image = UIImage(systemName: "circle", withConfiguration: config)
                self.checkmarkImage.tintColor = UIColor.tkSecondaryText
                // 기본 glass
                self.contentView.backgroundColor = UIColor.tkSurface
                self.contentView.layer.borderColor = UIColor.tkSeparator.resolvedColor(with: self.traitCollection).cgColor
            }
        }

        if animated {
            UIView.transition(with: checkmarkImage, duration: 0.2, options: .transitionCrossDissolve, animations: actions)
        } else {
            actions()
        }
    }

    private func setupStyles() {
        automaticallyUpdatesBackgroundConfiguration = false
        automaticallyUpdatesContentConfiguration = false
        backgroundConfiguration = .clear()
        contentView.backgroundColor = UIColor.tkSurface
        contentView.layer.cornerRadius = 14
        contentView.layer.borderWidth = 0.5
        contentView.layer.borderColor = UIColor.tkSeparator.resolvedColor(with: self.traitCollection).cgColor
        contentView.clipsToBounds = true
    }

    private func setupSubViews() {
        contentView.addSubview(checkmarkContainer)
        checkmarkContainer.addSubview(checkmarkImage)

        contentView.addSubview(wrapperView)
        wrapperView.addSubview(iconView)
        wrapperView.addSubview(contentStackView)

        headerStackView.addArrangedSubview(title)
        headerStackView.addArrangedSubview(updatedAt)

        contentStackView.addArrangedSubview(headerStackView)
        contentStackView.addArrangedSubview(body)
    }

    private func setupSubViewLayouts() {
        checkmarkContainer.translatesAutoresizingMaskIntoConstraints = false
        checkmarkImage.translatesAutoresizingMaskIntoConstraints = false
        wrapperView.translatesAutoresizingMaskIntoConstraints = false
        iconView.translatesAutoresizingMaskIntoConstraints = false
        contentStackView.translatesAutoresizingMaskIntoConstraints = false

        checkmarkWidthConstraint = checkmarkContainer.widthAnchor.constraint(equalToConstant: 0)
        let minHeight = wrapperView.heightAnchor.constraint(greaterThanOrEqualToConstant: 78)
        minHeight.priority = .defaultHigh

        NSLayoutConstraint.activate([
            // CheckmarkContainer: 좌측, 세로 꽉 참
            checkmarkContainer.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            checkmarkContainer.topAnchor.constraint(equalTo: contentView.topAnchor),
            checkmarkContainer.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            checkmarkWidthConstraint,

            // CheckmarkImage: 컨테이너 중앙
            checkmarkImage.centerXAnchor.constraint(equalTo: checkmarkContainer.centerXAnchor),
            checkmarkImage.centerYAnchor.constraint(equalTo: checkmarkContainer.centerYAnchor),

            // WrapperView: checkmarkContainer 우측부터 끝
            wrapperView.leadingAnchor.constraint(equalTo: checkmarkContainer.trailingAnchor),
            wrapperView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            wrapperView.topAnchor.constraint(equalTo: contentView.topAnchor),
            wrapperView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            minHeight,

            // Icon
            iconView.leadingAnchor.constraint(equalTo: wrapperView.leadingAnchor, constant: 16),
            iconView.centerYAnchor.constraint(equalTo: wrapperView.centerYAnchor),
            iconView.topAnchor.constraint(greaterThanOrEqualTo: wrapperView.topAnchor, constant: 16),
            iconView.bottomAnchor.constraint(lessThanOrEqualTo: wrapperView.bottomAnchor, constant: -16),
            iconView.widthAnchor.constraint(equalToConstant: 44),
            iconView.heightAnchor.constraint(equalTo: iconView.widthAnchor),

            // Content Stack
            contentStackView.centerYAnchor.constraint(equalTo: wrapperView.centerYAnchor),
            contentStackView.topAnchor.constraint(greaterThanOrEqualTo: wrapperView.topAnchor, constant: 14),
            contentStackView.bottomAnchor.constraint(lessThanOrEqualTo: wrapperView.bottomAnchor, constant: -14),
            contentStackView.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 12),
            contentStackView.trailingAnchor.constraint(equalTo: wrapperView.trailingAnchor, constant: -16),
        ])
    }
}
