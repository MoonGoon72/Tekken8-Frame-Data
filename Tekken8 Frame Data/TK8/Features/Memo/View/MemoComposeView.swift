//
//  MemoComposeView.swift
//  TK8
//

import Foundation
import UIKit

final class MemoComposeView: BaseView {

    // MARK: - Character chip

    private let characterChipButton: UIButton = {
        var config = UIButton.Configuration.plain()
        config.cornerStyle = .capsule
        config.baseForegroundColor = UIColor.tkSecondaryText
        config.image = UIImage(
            systemName: "chevron.down",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .medium)
        )
        config.imagePlacement = .trailing
        config.imagePadding = 4
        config.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 10)
        config.background.backgroundColor = UIColor.tkSurface

        let button = UIButton(configuration: config)
        button.titleLabel?.font = .systemFont(ofSize: 14)
        return button
    }()
    private let characterIconView: UIImageView = {
        let view = UIImageView()
        view.contentMode = .scaleAspectFill
        view.clipsToBounds = true
        view.layer.cornerRadius = 8
        view.backgroundColor = UIColor.tkMutedSurface
        return view
    }()
    private let characterRow = UIView()

    // MARK: - Text views

    private let titleTextView: UITextView = {
        let textView = UITextView()
        textView.accessibilityIdentifier = "memo.editor.title"
        textView.font = .systemFont(ofSize: 22, weight: .semibold)
        textView.textColor = .tkPrimaryText
        textView.backgroundColor = .clear
        textView.isScrollEnabled = false
        textView.textContainerInset = .zero
        textView.textContainer.lineFragmentPadding = 0
        return textView
    }()
    private let titlePlaceholder: UILabel = {
        let label = UILabel()
        label.text = "Title".localized()
        label.font = .systemFont(ofSize: 22, weight: .semibold)
        label.textColor = UIColor.tkSecondaryText
        return label
    }()

    private let separator: UIView = {
        let view = UIView()
        view.backgroundColor = UIColor.tkSeparator
        return view
    }()

    private let bodyTextView: UITextView = {
        let textView = UITextView()
        textView.accessibilityIdentifier = "memo.editor.body"
        textView.font = .systemFont(ofSize: 16)
        textView.textColor = .tkPrimaryText
        textView.backgroundColor = .clear
        textView.alwaysBounceVertical = true
        textView.keyboardDismissMode = .interactive
        textView.textContainerInset = .zero
        textView.textContainer.lineFragmentPadding = 0
        return textView
    }()
    private let readingScrollView = UIScrollView()
    private let readingTitleLabel: UILabel = {
        let label = UILabel()
        label.numberOfLines = 0
        label.textColor = .tkPrimaryText
        label.accessibilityTraits.insert(.header)
        return label
    }()
    private let readingSeparator: UIView = {
        let view = UIView()
        view.backgroundColor = .tkSeparator
        return view
    }()
    private let readingBodyView: UITextView = {
        let textView = UITextView()
        textView.isEditable = false
        textView.isScrollEnabled = false
        textView.backgroundColor = .clear
        textView.textContainerInset = .zero
        textView.textContainer.lineFragmentPadding = 0
        return textView
    }()

    private let bodyPlaceholder: UILabel = {
        let label = UILabel()
        label.text = "Write your memo here...".localized()
        label.font = .systemFont(ofSize: 16)
        label.textColor = UIColor.tkSecondaryText
        return label
    }()

    // MARK: - Public

    var titleContent: String { titleTextView.text }
    var bodyContent: String { bodyTextView.text }

    var onCharacterChipTapped: (() -> Void)?

    override func setupStyles() {
        super.setupStyles()
        self.backgroundColor = .tkBackground
        titleTextView.tintColor = UIColor.tkPositive
        bodyTextView.tintColor = UIColor.tkPositive
        updateFonts()
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: MemoComposeView, _) in
            view.updateFonts()
            if !view.readingScrollView.isHidden {
                view.renderReadingBody()
            }
        }
    }

    override func setupSubviews() {
        super.setupSubviews()
        addSubview(characterRow)
        characterRow.addSubview(characterIconView)
        characterRow.addSubview(characterChipButton)

        addSubview(titleTextView)
        addSubview(titlePlaceholder)
        addSubview(separator)
        addSubview(bodyTextView)
        addSubview(bodyPlaceholder)
        addSubview(readingScrollView)
        readingScrollView.addSubview(readingTitleLabel)
        readingScrollView.addSubview(readingSeparator)
        readingScrollView.addSubview(readingBodyView)

        characterChipButton.addTarget(self, action: #selector(chipTapped), for: .touchUpInside)
    }

    override func setupSubviewLayouts() {
        super.setupSubviewLayouts()
        setupConstraints()
    }

    // MARK: - Configure

    func configure(memo: Memo?) {
        titleTextView.text = memo?.title ?? ""
        bodyTextView.text = memo?.rawBody ?? ""
        updatePlaceholders()
    }

    func setEditing(_ isEditing: Bool, resetReadingScrollOffset: Bool = true) {
        let readingOffset = readingScrollView.contentOffset
        titleTextView.isEditable = isEditing
        bodyTextView.isEditable = isEditing
        characterChipButton.isUserInteractionEnabled = isEditing
        if var configuration = characterChipButton.configuration {
            configuration.image = isEditing ? UIImage(
                systemName: "chevron.down",
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .medium)
            ) : nil
            characterChipButton.configuration = configuration
        }
        titleTextView.isHidden = !isEditing
        separator.isHidden = !isEditing
        bodyTextView.isHidden = !isEditing
        readingScrollView.isHidden = isEditing
        if !isEditing {
            readingTitleLabel.text = titleContent
            renderReadingBody()
            if resetReadingScrollOffset {
                readingScrollView.setContentOffset(.zero, animated: false)
            } else {
                layoutIfNeeded()
                let insets = readingScrollView.adjustedContentInset
                let maximumY = max(-insets.top, readingScrollView.contentSize.height - readingScrollView.bounds.height + insets.bottom)
                let clampedY = max(-insets.top, min(readingOffset.y, maximumY))
                let offset = CGPoint(x: readingOffset.x, y: clampedY)
                readingScrollView.setContentOffset(offset, animated: false)
            }
        }
        updatePlaceholders()
    }

    private func updateFonts() {
        let titleFont = UIFontMetrics(forTextStyle: .title2).scaledFont(
            for: .systemFont(ofSize: 22, weight: .semibold), compatibleWith: traitCollection
        )
        let bodyFont = UIFont.preferredFont(forTextStyle: .body, compatibleWith: traitCollection)
        titleTextView.font = titleFont
        titlePlaceholder.font = titleFont
        readingTitleLabel.font = titleFont
        bodyTextView.font = bodyFont
        bodyPlaceholder.font = bodyFont
    }

    private func renderReadingBody() {
        readingBodyView.attributedText = MemoMarkdownRenderer.render(bodyContent, traits: traitCollection)
    }

    func updateCharacter(name: String, image: UIImage?) {
        characterChipButton.setTitle(name, for: .normal)
        characterIconView.image = image ?? UIImage(named: "mokujin")
    }

    func scrollCaretToVisible(in textView: UITextView) {
        guard let selectedRange = textView.selectedTextRange else { return }

        let caretRect = textView.caretRect(for: selectedRange.end)
        textView.scrollRectToVisible(caretRect.insetBy(dx: 0, dy: -12), animated: true)
    }

    // MARK: - Private

    @objc private func chipTapped() {
        onCharacterChipTapped?()
    }

}

extension MemoComposeView {
    func updatePlaceholders() {
        titlePlaceholder.isHidden = !titleTextView.isEditable || !titleContent.isEmpty
        bodyPlaceholder.isHidden = !bodyTextView.isEditable || !bodyContent.isEmpty
    }

    func focusBody() {
        bodyTextView.becomeFirstResponder()
    }

    func setTextViewDelegate(_ delegate: UITextViewDelegate) {
        titleTextView.delegate = delegate
        bodyTextView.delegate = delegate
    }

    // ViewController에서 어떤 textView인지 구분할 수 있도록
    var titleField: UITextView { titleTextView }
    var bodyField: UITextView { bodyTextView }
}

private extension MemoComposeView {
    func setupConstraints() {
        characterRow.translatesAutoresizingMaskIntoConstraints = false
        characterIconView.translatesAutoresizingMaskIntoConstraints = false
        characterChipButton.translatesAutoresizingMaskIntoConstraints = false
        titleTextView.translatesAutoresizingMaskIntoConstraints = false
        titlePlaceholder.translatesAutoresizingMaskIntoConstraints = false
        separator.translatesAutoresizingMaskIntoConstraints = false
        bodyTextView.translatesAutoresizingMaskIntoConstraints = false
        readingScrollView.translatesAutoresizingMaskIntoConstraints = false
        readingTitleLabel.translatesAutoresizingMaskIntoConstraints = false
        readingSeparator.translatesAutoresizingMaskIntoConstraints = false
        readingBodyView.translatesAutoresizingMaskIntoConstraints = false
        bodyPlaceholder.translatesAutoresizingMaskIntoConstraints = false

        NSLayoutConstraint.activate([
            // Character row
            characterRow.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor, constant: 12),
            characterRow.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            characterRow.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -20),

            characterIconView.leadingAnchor.constraint(equalTo: characterRow.leadingAnchor),
            characterIconView.centerYAnchor.constraint(equalTo: characterRow.centerYAnchor),
            characterIconView.widthAnchor.constraint(equalToConstant: 32),
            characterIconView.heightAnchor.constraint(equalToConstant: 32),

            characterChipButton.leadingAnchor.constraint(equalTo: characterIconView.trailingAnchor, constant: 8),
            characterChipButton.centerYAnchor.constraint(equalTo: characterRow.centerYAnchor),
            characterChipButton.trailingAnchor.constraint(equalTo: characterRow.trailingAnchor),
            characterRow.heightAnchor.constraint(equalToConstant: 32),

            // Title
            titleTextView.topAnchor.constraint(equalTo: characterRow.bottomAnchor, constant: 16),
            titleTextView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            titleTextView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20),

            titlePlaceholder.topAnchor.constraint(equalTo: titleTextView.topAnchor),
            titlePlaceholder.leadingAnchor.constraint(equalTo: titleTextView.leadingAnchor),

            // Separator
            separator.topAnchor.constraint(equalTo: titleTextView.bottomAnchor, constant: 12),
            separator.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            separator.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20),
            separator.heightAnchor.constraint(equalToConstant: 0.5),

            // Body
            bodyTextView.topAnchor.constraint(equalTo: separator.bottomAnchor, constant: 12),
            bodyTextView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            bodyTextView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20),
            bodyTextView.bottomAnchor.constraint(equalTo: keyboardLayoutGuide.topAnchor, constant: -12),

            // Reading content scrolls as one document.
            readingScrollView.topAnchor.constraint(equalTo: characterRow.bottomAnchor),
            readingScrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            readingScrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            readingScrollView.bottomAnchor.constraint(equalTo: safeAreaLayoutGuide.bottomAnchor),

            readingTitleLabel.topAnchor.constraint(equalTo: readingScrollView.contentLayoutGuide.topAnchor, constant: 16),
            readingTitleLabel.leadingAnchor.constraint(equalTo: readingScrollView.contentLayoutGuide.leadingAnchor, constant: 20),
            readingTitleLabel.trailingAnchor.constraint(equalTo: readingScrollView.contentLayoutGuide.trailingAnchor, constant: -20),
            readingTitleLabel.widthAnchor.constraint(equalTo: readingScrollView.frameLayoutGuide.widthAnchor, constant: -40),

            readingSeparator.topAnchor.constraint(equalTo: readingTitleLabel.bottomAnchor, constant: 12),
            readingSeparator.leadingAnchor.constraint(equalTo: readingTitleLabel.leadingAnchor),
            readingSeparator.trailingAnchor.constraint(equalTo: readingTitleLabel.trailingAnchor),
            readingSeparator.heightAnchor.constraint(equalToConstant: 0.5),

            readingBodyView.topAnchor.constraint(equalTo: readingSeparator.bottomAnchor, constant: 12),
            readingBodyView.leadingAnchor.constraint(equalTo: readingTitleLabel.leadingAnchor),
            readingBodyView.trailingAnchor.constraint(equalTo: readingTitleLabel.trailingAnchor),
            readingBodyView.bottomAnchor.constraint(equalTo: readingScrollView.contentLayoutGuide.bottomAnchor, constant: -12),

            bodyPlaceholder.topAnchor.constraint(equalTo: bodyTextView.topAnchor),
            bodyPlaceholder.leadingAnchor.constraint(equalTo: bodyTextView.leadingAnchor),
        ])
    }
}
