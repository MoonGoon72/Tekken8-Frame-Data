//
//  MemoTests.swift
//  TK8Tests
//

@testable import TK8
import XCTest

final class MemoRepositoryTests: XCTestCase {
    var sut: DefaultMemoRepository!
    var coreDataManager: InMemoryCoreDataManager!

    override func setUp() {
        super.setUp()
        coreDataManager = InMemoryCoreDataManager()
        sut = DefaultMemoRepository(coreDataManager: coreDataManager)
    }

    override func tearDown() {
        sut = nil
        coreDataManager = nil
        super.tearDown()
    }

    // TODO(human): 아래 테스트 케이스들을 구현해주세요.
    // 힌트: save → fetchMemos 순서로 실제 동작을 검증합니다.

    func test_failedDeleteIsNotCommittedByALaterWrite() throws {
        let original = try sut.save(character: "common", title: "Original", body: "Body", isPinned: false)
        coreDataManager.saveError = CocoaError(.fileWriteOutOfSpace)

        XCTAssertThrowsError(try sut.delete(memo: original))
        XCTAssertEqual(try sut.fetchMemos(), [original])

        coreDataManager.saveError = nil
        let other = try sut.save(character: "common", title: "Other", body: "Body", isPinned: false)
        XCTAssertEqual(Set(try sut.fetchMemos()), [original, other])
    }

    func test_failedInsertAndUpdateDoNotLeakIntoLaterWrites() throws {
        let existing = try sut.save(character: "common", title: "Existing", body: "Original", isPinned: false)
        coreDataManager.saveError = NSError(domain: "MemoRepositoryTests", code: 1)
        XCTAssertThrowsError(try sut.save(character: "common", title: "Draft", body: "Unsaved", isPinned: false))
        var changed = existing
        changed.body = "Unsaved change"
        XCTAssertThrowsError(try sut.update(memo: changed))

        coreDataManager.saveError = nil
        let new = try sut.save(character: "common", title: "Draft", body: "Saved", isPinned: false)
        XCTAssertEqual(Set(try sut.fetchMemos()), [existing, new])
    }

    func test_save_저장_후_fetchMemos_에서_조회됨() throws {
        // given
        let memos = [Memo(
            id: UUID(),
            characterName: "Nina",
            title: "니나 오로성",
            body: "쉐캔을 잘해야함",
            isPinned: false,
            updatedAt: Date()
        ), Memo(
            id: UUID(),
            characterName: "Steve",
            title: "스티브 오로성",
            body: "위빙 잘하기",
            isPinned: false,
            updatedAt: Date()
        )
        ]
        // when
        try memos.forEach { XCTAssertNoThrow(try sut.save(character: $0.characterName, title: $0.title, body: $0.body, isPinned: $0.isPinned)) }
        // then
        let count = try sut.fetchMemos().count
        XCTAssertEqual(count, 2)
    }

    func test_fetchMemos_저장_없으면_빈_배열_반환() throws {
        // given & when
        let count = try sut.fetchMemos().count

        // then
        XCTAssertEqual(count, 0)
    }

    func test_update_수정_후_변경된_내용_반영() throws {
        // given: 저장 후 fetch해서 memo를 가져오고
        try sut.save(character: "Nina", title: "오로성", body: "쉐켄 잘하기", isPinned: false)
        var prevMemo = try sut.fetchMemos().first!
        // when: update 호출하고
        prevMemo.body = "아이보리 많이 쓰기"
        let savedMemo = try XCTUnwrap(sut.update(memo: prevMemo))
        let currentMemo = try XCTUnwrap(sut.fetchMemos().first)
        XCTAssertEqual(savedMemo, currentMemo)
        XCTAssertEqual(savedMemo.id, prevMemo.id)
        XCTAssertEqual(savedMemo.body, prevMemo.body)
        XCTAssertGreaterThan(savedMemo.updatedAt, prevMemo.updatedAt)
    }

    func test_updatePinReturnsSavedMemoWithOriginalTimestamp() throws {
        var memo = try sut.save(character: "Nina", title: "Punish", body: "Notes", isPinned: false)
        let originalDate = memo.updatedAt
        memo.isPinned = true

        let savedMemo = try XCTUnwrap(sut.update(memo: memo))

        XCTAssertTrue(savedMemo.isPinned)
        XCTAssertEqual(savedMemo.updatedAt, originalDate)
        XCTAssertEqual(try sut.fetchMemos(), [savedMemo])
    }

    func test_update_없는_메모는_저장하지_않고_nil_반환() throws {
        let missingMemo = Memo(
            id: UUID(),
            characterName: "Jin",
            title: "없는 메모",
            body: "저장되지 않아야 함",
            isPinned: false,
            updatedAt: Date()
        )

        XCTAssertNil(try sut.update(memo: missingMemo))
        XCTAssertTrue(try sut.fetchMemos().isEmpty)
    }

    func test_delete_삭제_후_fetchMemos_에서_사라짐() throws {
        // given
        let tmp = [Memo(
            id: UUID(),
            characterName: "Nina",
            title: "니나 오로성",
            body: "쉐캔을 잘해야함",
            isPinned: false,
            updatedAt: Date()
        ), Memo(
            id: UUID(),
            characterName: "Steve",
            title: "스티브 오로성",
            body: "위빙 잘하기",
            isPinned: false,
            updatedAt: Date()
        )
        ]
        try tmp.forEach { XCTAssertNoThrow(try sut.save(character: $0.characterName, title: $0.title, body: $0.body, isPinned: $0.isPinned)) }
        let memos = try sut.fetchMemos()
        let willDeleteMemo = memos[0]
        // when
        try sut.delete(memo: willDeleteMemo)
        // then
        let result = try sut.fetchMemos()
        XCTAssertEqual(result.filter { $0.id == willDeleteMemo.id }.count, 0)
    }
}


final class MemoListUpdateTests: XCTestCase {
    func test_updateReplacesByUUIDAndReappliesSearchAndSortWithoutFetching() throws {
        let repository = MockMemoRepository()
        let older = Memo(id: UUID(), characterName: "Nina", title: "jab", body: "", isPinned: false,
                         updatedAt: Date(timeIntervalSince1970: 1))
        let newer = Memo(id: UUID(), characterName: "Nina", title: "punish", body: "", isPinned: false,
                         updatedAt: Date(timeIntervalSince1970: 2))
        repository.memos = [newer, older]
        let viewModel = MemoViewModel(memoRepository: repository)
        try viewModel.fetch()
        viewModel.filter(by: "punish")
        XCTAssertEqual(viewModel.filteredMemos, [newer])
        repository.fetchError = CocoaError(.fileReadUnknown)
        repository.updateTimestamp = Date(timeIntervalSince1970: 3)
        var edited = older
        edited.title = "jab punish"
        var acknowledged: Memo?

        let saved = try XCTUnwrap(viewModel.update(memo: edited) { acknowledged = $0 })

        XCTAssertEqual(saved.updatedAt, repository.updateTimestamp)
        XCTAssertEqual(acknowledged, saved)
        XCTAssertEqual(viewModel.memos, [saved, newer])
        XCTAssertEqual(viewModel.filteredMemos, [saved, newer])

        repository.updateError = CocoaError(.fileWriteOutOfSpace)
        edited.title = "overwritten"
        XCTAssertThrowsError(try viewModel.update(memo: edited))
        XCTAssertEqual(viewModel.memos, [saved, newer])
        XCTAssertEqual(viewModel.filteredMemos, [saved, newer])

        repository.updateError = nil
        edited.title = "jab only"
        let noLongerMatching = try XCTUnwrap(viewModel.update(memo: edited))
        XCTAssertEqual(viewModel.filteredMemos, [newer])
        viewModel.resetFilter()
        XCTAssertEqual(viewModel.filteredMemos, [noLongerMatching, newer])
    }
}
