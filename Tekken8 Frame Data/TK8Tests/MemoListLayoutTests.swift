import UIKit
import XCTest
@testable import TK8

@MainActor
final class MemoListLayoutTests: XCTestCase {
    func test_emptyListCanEnterNavigationBeforeFirstLayout() {
        verifyNavigationLayout(itemCount: 0, size: CGSize(width: 320, height: 568))
    }

    func test_populatedListCanEnterNavigationBeforeFirstLayout() {
        verifyNavigationLayout(itemCount: 10, size: CGSize(width: 393, height: 852))
    }

    func test_selfSizingMemoCellPreservesReadableHeightOnNarrowAndLargeText() throws {
        let memo = Memo(
            id: UUID(),
            characterName: "Jin",
            title: "Very Long Memo Title That Should Truncate Cleanly Before Overlapping Date",
            body: "Very Long Memo Title That Should Truncate Cleanly Before Overlapping Date\nFirst line body preview text",
            isPinned: false,
            updatedAt: Date()
        )

        let compactHeight = try measureRenderedCellHeight(
            memo: memo,
            size: CGSize(width: 320, height: 568),
            contentSizeCategory: .large
        )
        XCTAssertGreaterThanOrEqual(compactHeight, 78)
        XCTAssertLessThan(compactHeight, 150)

        let accessibilityHeight = try measureRenderedCellHeight(
            memo: memo,
            size: CGSize(width: 320, height: 568),
            contentSizeCategory: .accessibilityExtraExtraLarge
        )
        XCTAssertGreaterThan(accessibilityHeight, compactHeight)
        XCTAssertTrue(accessibilityHeight.isFinite)
    }

    private func measureRenderedCellHeight(
        memo: Memo,
        size: CGSize,
        contentSizeCategory: UIContentSizeCategory
    ) throws -> CGFloat {
        let list = MemoListView()
        let collection = list.collectionView
        let dataSource = UICollectionViewDiffableDataSource<Int, UUID>(collectionView: collection) {
            collection, indexPath, _ in
            guard let cell = collection.dequeueReusableCell(
                withReuseIdentifier: MemoCollectionViewCell.reuseIdentifier,
                for: indexPath
            ) as? MemoCollectionViewCell else {
                return MemoCollectionViewCell()
            }
            cell.configure(memo: memo, image: nil)
            return cell
        }
        dataSource.supplementaryViewProvider = { collection, kind, indexPath in
            collection.dequeueReusableSupplementaryView(
                ofKind: kind,
                withReuseIdentifier: MemoSectionHeaderView.reuseIdentifier,
                for: indexPath
            )
        }
        var snapshot = NSDiffableDataSourceSnapshot<Int, UUID>()
        snapshot.appendSections([0])
        snapshot.appendItems([memo.id])
        dataSource.apply(snapshot, animatingDifferences: false)

        let root = UIViewController()
        let host = UIViewController()
        host.view = list
        root.addChild(host)
        root.view.addSubview(host.view)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            host.view.topAnchor.constraint(equalTo: root.view.topAnchor),
            host.view.leadingAnchor.constraint(equalTo: root.view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: root.view.trailingAnchor),
            host.view.bottomAnchor.constraint(equalTo: root.view.bottomAnchor),
        ])
        host.didMove(toParent: root)
        root.setOverrideTraitCollection(
            UITraitCollection(preferredContentSizeCategory: contentSizeCategory),
            forChild: host
        )

        let window = UIWindow(frame: CGRect(origin: .zero, size: size))
        window.rootViewController = root
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        root.view.layoutIfNeeded()
        list.layoutIfNeeded()
        collection.layoutIfNeeded()

        let cell = try XCTUnwrap(collection.cellForItem(at: IndexPath(item: 0, section: 0)) as? MemoCollectionViewCell)
        return withExtendedLifetime(dataSource) { cell.bounds.height }
    }

    private func verifyNavigationLayout(itemCount: Int, size: CGSize) {
        let list = MemoListView()
        let collection = list.collectionView
        // Navigation and snapshot updates can touch scroll geometry before Auto Layout.
        XCTAssertFalse(collection.frame.isInfinite)
        XCTAssertLessThanOrEqual(collection.bounds.width, size.width)
        XCTAssertLessThanOrEqual(collection.bounds.height, size.height)

        let dataSource = UICollectionViewDiffableDataSource<Int, Int>(collectionView: collection) {
            collection, indexPath, _ in
            collection.dequeueReusableCell(
                withReuseIdentifier: MemoCollectionViewCell.reuseIdentifier,
                for: indexPath
            )
        }
        dataSource.supplementaryViewProvider = { collection, kind, indexPath in
            collection.dequeueReusableSupplementaryView(
                ofKind: kind,
                withReuseIdentifier: MemoSectionHeaderView.reuseIdentifier,
                for: indexPath
            )
        }
        var snapshot = NSDiffableDataSourceSnapshot<Int, Int>()
        snapshot.appendSections([0])
        snapshot.appendItems(Array(0..<itemCount))
        dataSource.apply(snapshot, animatingDifferences: false)

        let controller = UIViewController()
        controller.view = list
        controller.navigationItem.searchController = UISearchController(searchResultsController: nil)
        controller.navigationItem.hidesSearchBarWhenScrolling = false
        let navigation = UINavigationController(rootViewController: UIViewController())
        let window = UIWindow(frame: CGRect(origin: .zero, size: size))
        window.rootViewController = navigation
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        navigation.pushViewController(controller, animated: false)
        window.layoutIfNeeded()
        list.layoutIfNeeded()
        collection.flashScrollIndicators()

        XCTAssertEqual(collection.frame, list.bounds)
        XCTAssertGreaterThan(collection.bounds.width, 0)
        XCTAssertGreaterThan(collection.bounds.height, 0)
        let inset = collection.adjustedContentInset
        let geometry = [collection.frame.origin.x, collection.frame.origin.y,
                        collection.bounds.width, collection.bounds.height,
                        collection.contentSize.width, collection.contentSize.height,
                        collection.contentOffset.x, collection.contentOffset.y,
                        inset.top, inset.left, inset.bottom, inset.right]
        XCTAssertTrue(geometry.allSatisfy { $0.isFinite })
        withExtendedLifetime(dataSource) {}
    }
}
