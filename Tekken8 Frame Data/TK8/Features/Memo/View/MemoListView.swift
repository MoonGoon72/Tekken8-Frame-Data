//
//  MemoListView.swift
//  TK8
//

import Foundation
import UIKit

final class MemoListView: BaseView {
    var leadingSwipeActionsProvider: ((IndexPath) -> UISwipeActionsConfiguration?)?
    var trailingSwipeActionsProvider: ((IndexPath) -> UISwipeActionsConfiguration?)?

    // MARK: SubView

    let collectionView: UICollectionView = {
        let collectionView = UICollectionView(frame: .zero, collectionViewLayout: UICollectionViewFlowLayout())
        collectionView.register(
            MemoCollectionViewCell.self,
            forCellWithReuseIdentifier: MemoCollectionViewCell.reuseIdentifier
        )
        collectionView.register(
            MemoSectionHeaderView.self,
            forSupplementaryViewOfKind: UICollectionView.elementKindSectionHeader,
            withReuseIdentifier: MemoSectionHeaderView.reuseIdentifier
        )
        return collectionView
    }()

    override init(frame: CGRect) {
        super.init(frame: frame)
        collectionView.setCollectionViewLayout(makeLayout(), animated: false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func setupSubviews() {
        super.setupSubviews()
        addSubview(collectionView)
    }

    override func setupSubviewLayouts() {
        super.setupSubviewLayouts()
        setupCollecionViewLayout()
    }

    override func setupStyles() {
        super.setupStyles()
        collectionView.backgroundColor = .tkBackground
    }

    // MARK: Custom methods

    func collecionViewDelegate(_ delegate: UICollectionViewDelegate) {
        collectionView.delegate = delegate
    }
}

private extension MemoListView {
    func makeLayout() -> UICollectionViewCompositionalLayout {
        UICollectionViewCompositionalLayout { [weak self] _, layoutEnvironment in
            var configuration = UICollectionLayoutListConfiguration(appearance: .plain)
            configuration.showsSeparators = false
            configuration.backgroundColor = .clear
            configuration.headerMode = .supplementary
            configuration.leadingSwipeActionsConfigurationProvider = { [weak self] indexPath in
                self?.leadingSwipeActionsProvider?(indexPath)
            }
            configuration.trailingSwipeActionsConfigurationProvider = { [weak self] indexPath in
                self?.trailingSwipeActionsProvider?(indexPath)
            }

            let section = NSCollectionLayoutSection.list(using: configuration, layoutEnvironment: layoutEnvironment)
            section.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 8, bottom: 16, trailing: 8)
            section.interGroupSpacing = 10
            return section
        }
    }

    func setupCollecionViewLayout() {
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        
        NSLayoutConstraint.activate([
            collectionView.topAnchor.constraint(equalTo: self.topAnchor),
            collectionView.bottomAnchor.constraint(equalTo: self.bottomAnchor),
            collectionView.leadingAnchor.constraint(equalTo: self.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: self.trailingAnchor),
        ])
    }
}
