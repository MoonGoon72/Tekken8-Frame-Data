# TK8 Architecture

이 문서는 현재 저장소의 코드와 Xcode 설정을 기준으로 TK8 앱의 기술 스택, 디렉터리 구성, 주요 모듈 책임, 데이터 흐름을 설명한다. 구조 변경 작업에서는 이 문서를 기준선으로 사용하고, 실제 구조가 달라지면 같은 작업에서 함께 갱신한다.

- 기준일: 2026-12-09
- 앱 타깃: `TK8` (`Tekken8 Frame Data` scheme); 배너 미디에이션 검증 전용 `TK8 Unity Mediation Test`, 로컬 결제 검증용 `TK8 StoreKit Test` shared scheme(Run: StoreKit fixture, Test: `TK8Tests` 전체)
- 최소 지원 버전: iOS 17.0
- 기본 구조: MVVM + Repository Pattern + 수동 Dependency Injection

## 전체 구조

```text
AppDelegate / SceneDelegate
          |
          v
     DIContainer
          |
          v
UIKit ViewController ------> SwiftUI Cell / Filter
          |
      Combine binding
          |
          v
       ViewModel
          |
    Repository Protocol
          |
          +-------------------+--------------------+--------------------+--------------------+
          |                   |                    |                    |                    |
          v                   v                    v                    v                    v
  Supabase/PostgREST      Core Data           UserDefaults       Video metadata      CloudKit Private DB
                          (cache + memo)      (version +          repository         (TK8 Pro memo sync)
                                               preference +            |             + Local Snapshots
                                               sync state)             v
                                                                 move_video
```

기술 보조 영상은 Supabase의 연결 metadata 조회와 별도로 전송된다. `move_video`는 원격에 적용됐고 37개 캐릭터의 활성 연결 3,508건이 있다(2026-09-30 대조). 이 metadata mapping은 기술 고정키와 Cloudflare R2 `object_key`만 연결하고 영상 파일은 **Cloudflare R2 Object Storage**에 둔다. 앱의 `MOVE_VIDEO_BASE_URL`은 영상용 커스텀 도메인 `https://video.tk8moves.bid`로 설정하며 `AVPlayer → R2`로 직접 재생한다. 2026-10-04 Steve Heat Burst 객체의 HTTPS 응답을 확인했다. 비공개 R2 운영에서는 URL 발급 함수가 R2 서명 URL만 반환하며 영상 바이트는 R2에서 받는다. 세부 공개/비공개 선택과 시범 운영 조건은 비공개 [Tekken8-Data-Ops 설계 문서](https://github.com/MoonGoon72/Tekken8-Data-Ops/blob/main/docs/move-video-design.md)를 따른다.

`SceneDelegate`가 `DIContainer`를 소유하고 루트 화면을 조립한다. 화면 전환은 `UINavigationController`와 각 ViewController가 담당하며, ViewModel은 Repository protocol에 의존한다. Repository 구현체가 Supabase와 로컬 저장소를 선택하고 DTO를 통해 원격/영속 모델을 앱 도메인 모델로 변환한다.

## 기술 스택

| 구분 | 기술 및 용도 |
|---|---|
| 언어/플랫폼 | Swift 5, iOS 17.0+ |
| UI | UIKit 기반 화면과 navigation, SwiftUI 기반 셀·필터·작은 컴포넌트, `UIHostingConfiguration`/`UIHostingController` 브리지 |
| 상태/바인딩 | Combine의 `@Published`, `AnyPublisher`, `sink` |
| 비동기 | Swift Concurrency의 `async/await`, `Task`, `TaskGroup` |
| 아키텍처 | MVVM, Repository Pattern, protocol 기반 의존성 역전, `DIContainer` 수동 조립 |
| 원격 데이터 | Supabase Swift SDK, PostgREST (`character`, `move`, 버전 테이블; `move_video` adapter와 원격 schema 적용) |
| 원격 파일 | `character.image_url`에 저장된 공개 캐릭터 이미지 URL (현재 Google Drive 호스팅) |
| 로컬 데이터 | Core Data (`CharacterEntity`, `MoveEntity`, `MemoEntity` — `Tekken8FrameDataV3.xcdatamodel`에 `MemoEntity.pinUpdatedAt`, `MemoEntity.cloudSystemFields`, `PendingMemoSyncEntity` 포함) 및 로컬 복구 스냅샷(`Application Support/MemoSyncSnapshots/`, `isExcludedFromBackup = true`) |
| 원격 동기화 | CloudKit Private DB(`iCloud.com.moongoon.TK8`, custom zone `MemoZone`, record type `Memo`), iOS 17 `CKSyncEngine`, Silent Push(`TK8.entitlements`, `UIBackgroundModes: remote-notification`) |
| 설정 저장 | UserDefaults 및 `UserDefaultsManageable` |
| 테마 | 기본 다크, 선택형 라이트/시스템 추종. `AppAppearance`의 window trait와 역할별 Asset Catalog 색상을 UIKit/SwiftUI가 공유 |
| 이미지 캐시 | `NSCache` + 앱 Caches 디렉터리 + `URLSession` |
| 다국어 | String Catalog(`Localizable.xcstrings`) + 프레임 데이터 규칙 기반 한/영 변환 |
| 분석 | Firebase Analytics + Firebase Remote Config |
| 결제 | StoreKit 2의 `remove_ad` 비소모품(앱 내 표시명 `TK8 Pro`). 자체 결제 서버·구매 boolean 저장 없이 검증된 거래로 광고 제거 및 iCloud 메모 동기화 권한 판단 |
| 광고 | Google Mobile Ads의 하단 adaptive 배너와 기술표의 네이티브 카드. UMP가 광고 요청을 허용한 뒤 요청하고 Remote Config로 표시를 중단할 수 있음 |
| 테스트 | XCTest, in-memory Core Data, Supabase 경계 테스트 |
| 의존성 관리 | Swift Package Manager; 직접 의존성은 `supabase-swift`, `firebase-ios-sdk`, Google Mobile Ads package, Google의 Unity Ads mediation adapter(SPM 내부 Unity Ads SDK 포함) |
| CI | GitHub Actions에서 `.swiftlint.yml` 기준 SwiftLint 검사 및 SPM resolve 후 iOS Simulator용 clean build, Xcode Cloud에서 `main` 변경 시 Archive 및 TestFlight 전달 |

패키지의 정확한 해상 버전은 `TK8.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`가 기준이다.

## 폴더 구조

```text
.
├── Tekken8 Frame Data/
│   ├── TK8/                         # 앱 타깃 소스(file-system synchronized group)
│   │   ├── App/                     # AppDelegate, SceneDelegate, DIContainer
│   │   ├── Features/
│   │   │   ├── Character/           # 캐릭터 목록·검색·레이아웃·이미지 표시
│   │   │   ├── Memo/                # 메모 CRUD, 검색, pin, import/export
│   │   │   │   └── CharacterSelection/ # 메모 작성 중 캐릭터 선택
│   │   │   ├── Move/                # 기술 목록, 검색/필터, 현지화
│   │   │   │   ├── Command/         # 커맨드 상수와 파싱
│   │   │   │   ├── Filter/          # 프레임·속성 필터 UI
│   │   │   │   ├── Translator/      # 한/영 변환과 커맨드 렌더링
│   │   │   │   └── Video/           # 영상 상세, 재생 세션, 카드 전환
│   │   │   ├── Onboarding/          # 버전별 온보딩 표시
│   │   │   └── Settings/            # 버전 정보, 문의, TK8 Pro 구매·복원·Apple 환불 링크, iCloud 메모 동기화 관리, 복구 지점 미리보기·복원
│   │   ├── Data/
│   │   │   ├── Repositories/        # Repository protocol/구현체, 데이터 출처 선택과 프레임 캐시 정책
│   │   │   ├── Mapping/             # DTO와 영속 모델 매핑
│   │   │   ├── Network/             # Supabase adapter와 범용 URLSession 추상화
│   │   │   └── Persistence/         # Core Data/UserDefaults adapter, 캐시 교체 알림
│   │   ├── Services/
│   │   │   ├── Analytics/           # 분석 이벤트와 검색 추적
│   │   │   ├── Ads/                 # 배너·네이티브 광고 서비스
│   │   │   ├── Purchases/           # StoreKit TK8 Pro(`remove_ad`) 권한·거래 처리
│   │   │   ├── MemoSync/            # CKSyncEngine 기반 iCloud 메모 동기화, 병합, 로컬 복구 스냅샷
│   │   │   ├── ImageCache/          # 이미지 캐시 구현과 계약
│   │   │   └── FrameDataVersion/    # 버전 비교와 프레임 캐시 갱신
│   │   ├── Shared/
│   │   │   ├── UI/                  # 공통 View/Controller, 재사용 식별자
│   │   │   └── Localization/        # 공통 문자열 현지화
│   │   ├── Assets.xcassets/         # 캐릭터·커맨드·색상·앱 아이콘 에셋
│   │   ├── Localizable.xcstrings    # UI 현지화 문자열
│   │   ├── TK8.entitlements         # CloudKit(`iCloud.com.moongoon.TK8`) 및 Push Notifications 권한
│   │   └── Tekken8FrameData.xcdatamodeld/
│   ├── TK8Tests/                    # 도메인/번역/필터/영상/메모 단위 테스트
│   ├── SupabaseAPITests/            # Supabase adapter 경계 테스트
│   ├── ci_scripts/                  # Xcode Cloud build 전 설정 생성 스크립트
│   └── TK8.xcodeproj/               # 타깃, scheme, build setting, SPM 설정
├── docs/                            # 앱 아키텍처와 제품 문서
└── .github/workflows/               # 빌드 CI와 Supabase wake-up 작업
```

`Tekken8 Frame Data/View/MainViewController.swift`는 `TK8` file-system synchronized group 밖에 있는 빈 초기 파일이며 현재 앱 타깃의 실행 흐름에는 참여하지 않는다. `Data/Network`의 `DefaultNetworkService`도 범용 URLSession 구현으로 남아 있지만 현재 DI는 `SupabaseManager`를 직접 사용한다.

폴더는 코드의 소유 책임을 기준으로 정한다. `App`은 시작과 DI 조립, `Features`는 사용자 기능별 화면·상태·규칙, `Data`는 조회·저장·출처 선택·매핑, `Services`는 여러 기능에서 사용하는 서비스, `Shared`는 특정 기능을 몰라도 쓸 수 있는 공통 UI·현지화를 소유한다. extension도 문법 대신 기능 소유권을 따른다. 커맨드 파싱·상수와 `LocalizedMove` 정렬은 `Features/Move`에 두고, 프레임 캐시 교체 알림은 `Data/Persistence/CoreData`에 둔다. 기능 내부의 Controller/View/ViewModel/Model 구분은 유지하고, 파일이 많은 하위 기능만 별도로 묶는다.

이번 변경은 파일 위치만 정리한다. 모든 Swift 파일 내용, 단일 앱 target, DI 조립, UIKit/SwiftUI 경계, Repository·캐시 흐름을 유지한다. 폴더는 별도 Swift module이나 접근 제어 경계를 만들지 않는다. Xcode의 `SupabaseAPITests` 파일 동기화 예외 경로는 새 위치에 맞춰 유지한다.

## 주요 모듈과 책임

| 모듈 | 주요 타입 | 책임 |
|---|---|---|
| App/DI | `AppDelegate`, `SceneDelegate`, `DIContainer` | Firebase 초기화·수집 정책, 창/루트 navigation 구성, manager·repository·view model·view controller·analytics·광고 서비스 조립 |
| Features/Character | `CharacterListViewController`, `CharacterListViewModel` | 캐릭터 조회/검색/정렬, list/grid 전환, 이미지 로딩, 기술·메모·설정 화면 진입 |
| Features/Move | `MoveListViewController`, `MoveListViewModel`, `MoveVideoPlayerViewController`, `TranslatorEngine` | 캐릭터별 기술 조회, 언어별 변환, 섹션 정렬, 키워드·속성·프레임 필터, 영상 metadata 갱신, 선택 셀에서 확대되는 상세 카드·상호작용 전환, 화면 범위 반복 재생 |
| Features/Memo | `MemoListViewController`, `MemoComposeViewController`, `MemoViewModel`, `MemoComposeViewModel` | 로컬 메모 CRUD, pin/검색, 캐릭터 연결, `.tk8memos` 무료 백업 import/export, `...` 메뉴 iCloud 동기화/업셀 진입점, 편집 중 입력 보호 및 읽기 모드 원격 갱신 |
| Data/Repositories | `DefaultCharacterRepository`, `DefaultMoveRepository`, `DefaultMoveVideoRepository`, `DefaultMemoRepository` | 데이터 출처 선택, 캐시 우선 조회, 원격 결과 저장, Data/Mapping을 통한 Core Data entity와 domain model 매핑; 메모 변경 시 `MemoCloudSyncService` 알림 및 스냅샷 복원(`restore`) 처리 |
| Data/Network | `SupabaseManager` | `character`, `move`, `frame_data_version`, `tekken_version` 조회; `move_video` metadata query adapter (원격 table 적용) |
| Data/Persistence | `CoreDataManager`, `UserDefaultsManager`, `CharacterLayoutPreference` | Core Data context/save/fetch/delete, 버전·온보딩·목록 레이아웃·iCloud 동기화 상태 보존 |
| Services/FrameDataVersion | `VersionManager` | 로컬 데이터 스키마 및 서버 프레임 데이터 버전을 비교해 캐릭터/기술 캐시 갱신 |
| Services/ImageCache | `ImageCacheManager`, `CacheManageable` | 이미지 메모리/디스크 캐시와 캐시 계약 |
| Services/Analytics | `AnalyticsClient`, `SearchAnalyticsTracker` | Firebase 이벤트 어댑터, 수동 화면 추적, 검색 디바운스·중복 제거 |
| Services/Ads | `BannerAdService`, `ScreenAdHosting`, `NativeAdHost`, `CompactNativeAdView`, `BannerAdHost`, `NativeMoveAdLoader` | Remote Config·UMP 기반 광고 허용 판정과 배너·네이티브 광고 요청/생명주기 |
| Services/MemoSync | `MemoCloudSyncService`, `CloudKitMemoSyncTransport`, `CoreDataMemoSyncStorage`, `MemoCloudSyncMerge`, `UserDefaultsMemoCloudSyncPreferenceStore`, `FileMemoRecoverySnapshotStore` | `CKSyncEngine` 기반 `TK8 Pro` 양방향 메모 동기화, 필드 단위 LWW 병합(`updatedAt`·`pinUpdatedAt`), 오프라인 삭제 큐, 계정 전환 처리, 자동 로컬 복구 스냅샷 저장·정리 |
| Shared | base view/controller, `ReuseIdentifiable`, `String.localized()` | 공통 UI 생명주기·재사용 식별자·문자열 현지화 |
| Data/Mapping | `CharacterDTO`, `MoveDTO` | Repository 경계 안에서 도메인 모델과 Core Data entity 매핑 |
| Services/Purchases · Features/Settings | `AdRemovalPurchaseService`, `StoreKitAdRemovalStore`, `AdRemovalVerificationRecovery`, `SettingsPurchaseViewModel`, `MemoCloudSyncSettingsViewController`, `MemoRecoverySnapshotListViewController`, `MemoRecoverySnapshotDetailViewController` | StoreKit `TK8 Pro`(`remove_ad`) 권한·거래 생명주기, 설정 구매·iCloud 동기화 관리·복구 지점 미리보기/복원 UI. DI가 공유 서비스 조립 |
| Data tooling (별도 비공개 저장소) | `Tekken8-Data-Ops`의 `dashboard/`, `scripts/`, `supabase/` | Mac·Windows의 로컬 브라우저에서 비공개 Git 작업본의 CSV·R2 목록·확정 매핑을 다룬다. DB 쓰기 전 원격 차이와 입력 파일을 미리 확인한다. 작업 후 commit·push해야 소스 변경이 원격에 보존된다 |

## 저장 데이터의 소유권

| 데이터 | 원본/외부 저장소 | 로컬 저장소 | 갱신 기준 |
|---|---|---|---|
| 캐릭터 | Supabase `character` | Core Data `CharacterEntity` | 캐시가 비었을 때 fetch; 버전 갱신 시 다운로드 후 교체 |
| 기술 | 편집 원본: 비공개 `Tekken8-Data-Ops`의 캐릭터별 CSV; 앱 제공본: Supabase `move` | Core Data `MoveEntity` | 캐릭터별 캐시가 비었을 때 fetch; `sort_order` 순서 유지 |
| 기술 보조 영상 연결 | 검토 원본: 비공개 `Tekken8-Data-Ops`의 JSON; 앱 제공본: Supabase `move_video`의 `character_name`, `move_key`, R2 `object_key`, revision, enabled 상태 (2026-09-30 적용 3,508건) | 기술 화면 방문 중의 메모리 `[move.id: VideoReference]`만 사용. 영상 파일과 metadata를 Core Data/UserDefaults에 저장하지 않음 | 각 캐릭터 화면에서 별도 조회; 활성 연결 행을 탭할 때만 Cloudflare R2 HTTPS media URL 및 AVPlayer 생성 |
| 기술 보조 영상 파일 | Cloudflare R2 Object Storage | 앱 자체 영상 파일 캐시 없음 | 공개 커스텀 도메인 연결 시 R2가 앱에 직접 전송. 비공개로 운영하면 탭 시 R2 서명 URL을 발급받아 R2에서 전송 |
| 프레임 데이터 버전 | Supabase `frame_data_version` | UserDefaults `Version` | 전체 프레임 데이터 저장 성공 후 기록 |
| 철권 버전 문자열 | Supabase `tekken_version` | UserDefaults `TekkenVersion` | 프레임 데이터 버전이 오른 경우 함께 갱신 |
| 메모 | 기본 기기 로컬; `TK8 Pro` 동기화 ON 시 CloudKit Private DB(`iCloud.com.moongoon.TK8`, zone `MemoZone`, record `Memo`) | Core Data `MemoEntity` (`pinUpdatedAt`, `cloudSystemFields` 포함) | 사용자 CRUD, `.tk8memos` 백업 import, `CKSyncEngine` 양방향 동기화, 복구 지점 복원; 프레임 캐시 갱신 대상이 아님 |
| 로컬 복구 스냅샷 | 기기 로컬 전용(iCloud·CloudKit 미업로드) | `Application Support/MemoSyncSnapshots/` (`MemoBackupCodec` `.tk8memos` + `index.json`, `isExcludedFromBackup = true`) | 최초 동기화 직전, 원격 덮어쓰기·삭제 직전, 복구 지점 복원 직전에 자동 생성; 30일 경과 및 최근 20개 초과분 자동 정리 |
| iCloud 메모 동기화 설정·상태 | 기기 로컬 | UserDefaults `memo_icloud_sync_enabled`, `memo_icloud_sync_state`, `memo_icloud_last_synced_at`, `memo_icloud_has_completed_initial_sync`, `memo_icloud_pending_save_ids`, `memo_icloud_pending_delete_ids` | 토글 변경, `CKSyncEngine` 상태 직렬화, 오프라인 저장/삭제 큐 및 계정 전환 시 갱신 |
| 캐릭터 목록 모드 | 사용자 선택 | UserDefaults `characterLayout` | list/grid 토글 시 갱신 |
| 앱 테마 | 사용자 선택(최초/잘못된 저장값은 다크) | UserDefaults `app_theme` | 다크/라이트/시스템 선택 저장 성공 후 window에 즉시 적용 |
| 광고 제거 안내 처리 여부 | 사용자 닫기/알아보기 선택 | UserDefaults `ad_removal_notice_consumed` | 명시적 액션에서만 true 저장. 구매 권한 및 온보딩 revision과 독립 |
| 광고 제거 가격 인하 공지 처리 여부 | 사용자 닫기 또는 공지에서 구매 화면 표시 완료 | UserDefaults `ad_removal_price_notice_consumed.<캠페인 ID>` | 설치와 캠페인마다 독립적으로 저장 |
| 온보딩 표시 버전 | 앱 상수 | UserDefaults `onboarding_shown_version` | 현재 온보딩 버전 최초 표시 후 기록 |
| 캐릭터 이미지 | Asset Catalog 우선, 없으면 `character.image_url`의 외부 URL | `NSCache` + Caches 디렉터리 | 메모리 → 디스크 → 네트워크 순서 |

영어 기술 화면은 `move.command_en`과 `move.description_en` 원문을 필드별로 우선 표시한다. 두 필드는 선택 사항이며 Core Data `MoveEntity`에 저장한다. 값이 없으면 기존 한국어 필드와 공통 번역 규칙을 사용한다. 한국어 표시와 검색용 입력 표기는 기존 필드를 사용한다.

프레임 캐시 교체는 `CharacterEntity`와 `MoveEntity`만 대상으로 한다. `MemoEntity`는 별도로 보존한다.

## 런타임 데이터 흐름

### 앱 테마 및 설정

`DIContainer`는 기존 `UserDefaultsManageable`을 사용하는 `DefaultAppThemeRepository`와 앱 범위 `AppAppearance`를 조립한다. `SceneDelegate`가 root controller 생성 전에 window를 등록하고 저장한 테마를 적용한다. 최초/잘못된 값은 다크, 시스템 선택은 `overrideUserInterfaceStyle = .unspecified`로 iOS 변경을 따른다. Info.plist의 고정 `UIUserInterfaceStyle`은 지정하지 않고 window override로 기본 다크와 사용자 선택을 관리한다. 현재 앱은 단일 scene이며, 서비스는 등록 window를 약하게 보관한다. 선택은 저장 성공 후에만 발행·반영하므로 실패 시 기존 테마를 보존한다.

`SettingViewController`는 화면(테마)과 이용 및 지원(광고 제거/문의 및 필요한 개인정보/검사기)으로 구분하며 앱/철권 데이터 버전은 비대화형 footer에 표시한다. `ThemeSelectionViewController` sheet에서 다크/라이트/시스템을 선택하면 같은 window의 UIKit 모달과 SwiftUI hosting에 즉시 전파된다. `AppNavigationStyle`은 공통 navigation 배경/글자색을 맞추며, 설정만 큰 제목을 사용한다.

`TKBackground`, `TKSurface`, `TKMutedSurface`, `TKPrimaryText`, `TKSecondaryText`, `TKSeparator` 및 상태 색상은 light/dark variants를 가진 Asset Catalog 색상이다. 캐릭터/기술/메모/구매/영상 상세의 읽기 색상에서 사용하며 영상 영역의 검정/흰 컨트롤과 이미지 자산 자체는 유지한다. Memo 셀의 CALayer border처럼 CGColor를 보관하는 요소는 trait 변경 때 다시 해석한다. 데이터/캐시/구매/Analytics 계약은 변경하지 않는다.

### 캐릭터 선택 화면의 광고 제거 안내

`DIContainer`는 공유 `AdRemovalPurchaseService`, `DefaultAdRemovalNoticeRepository`, 번들의 `AdRemovalPriceCampaign`을 사용하는 `AdRemovalNoticeViewModel`을 캐릭터 목록에 주입한다. 캐릭터 공지와 구매 ViewModel은 `AdRemovalPriceCampaignProviding`을 통해 캠페인 상태와 비교 결과를 받는다. 캠페인 구현체는 일정과 스토어별 설정을 관리하며, 통화·가격 검증과 인하율 계산은 순수 Swift 값 타입 `AdRemovalPriceComparison`이 담당한다. 이전 실행의 온보딩 완료 여부는 첫 캐릭터 화면을 조립할 때 프로세스 단위로 읽는다. Repository는 기존 `UserDefaultsManageable`을 통해 일반 안내와 캠페인별 처리 여부를 저장한다.

UIKit `AdRemovalNoticeView`는 캐릭터 화면에서만 `BannerAdHost`의 선택적 accessory로 연결된다. Host는 실제 배너 로드 성공 시 공간을 확보하고 표시 상태를 ViewController에 알린다. 로딩 실패·화면 이탈·키보드·광고 중단은 전체 영역을 접는다. 가격 공지는 온보딩을 완료한 재방문자에게 배너가 보이고, 캠페인이 활성 상태이며 StoreKit에서 미구매와 캠페인 가격이 확인됐을 때 표시한다. 캠페인 기간 중 StoreKit에서 대상 밖 스토어를 확인하면 미처리 일반 안내를 표시한다. 스토어를 확인할 수 없거나 대상 스토어의 가격이 맞지 않거나 캠페인 공지가 이미 처리된 대상 스토어에서는 안내 슬롯을 접는다.

가격 공지는 닫기 또는 알아보기로 진입한 구매 화면의 첫 `viewDidAppear`에서 처리한다. 단순 노출이나 실패한 화면 이동은 공지를 처리하지 않는다. 알아보기와 설정은 DI의 공통 factory로 기존 `PurchaseNoticeViewController`를 연다. 가격 공지에서 진입하면 캠페인 조건과 StoreKit 가격을 다시 확인한 뒤 비교 가격을 표시한다. 공유 구매 서비스가 광고 제거 권한을 확인하면 안내를 접는다. 캠페인 일정 설정은 [광고 제거 구매 운영과 검증](in-app-purchase.md)을 따른다.

### 1. 앱 시작과 프레임 캐시 갱신

`SceneDelegate`는 캐시 우선 캐릭터 화면을 띄우고 버전을 비동기로 확인한다. 서버 버전이 오르거나 앱의 로컬 데이터 스키마가 바뀌면 `VersionManager`가 캐릭터와 각 캐릭터의 기술을 모두 메모리로 다운로드한다. 다운로드 끝에 서버 버전을 다시 확인한다.

Core Data는 별도 private queue 컨텍스트에서 캐릭터·기술 교체를 한 번의 저장으로 커밋한다. 다운로드·검증·저장 실패 시 기존 캐시와 버전을 유지한다. 저장이 성공하면 버전을 기록하고 `.frameDataReplaced`를 발행해 캐릭터 목록과 열려 있는 캐릭터의 기술 목록을 다시 읽는다. 기술 목록은 현재 검색어와 필터를 새 데이터에 재적용한다. 교체보다 먼저 시작한 캐시 미스 요청은 세대가 바뀌면 새 캐시를 사용한다. 교체 저장이 진행 중이면 개별 조회 응답을 캐시에 쓰지 않는다.

`FirebaseAutomaticScreenReportingEnabled`를 끄고 UIKit 화면의 `viewDidAppear`와 SwiftUI 필터의 `onAppear`에서 `AnalyticsClient`를 통해 안정적인 영문 `screen_view`를 수동 기록한다. 운영 빌드는 Firebase 수집을 사용하고, Debug 빌드는 `-FIRAnalyticsDebugEnabled` 실행 인자가 있을 때만 수집한다. 일반 Debug 및 테스트 호스트에서는 Firebase 초기화를 건너뛰고 DI에서 NoOp 클라이언트를 사용한다. 초기 수집값은 Info.plist에서 NO이며 허용된 실행에서만 활성화한다. 온보딩 종료 콜백으로 아래 화면의 분석 문맥과 버튼 노출을 복원한다.

새 기능 안내는 캐릭터 목록이 window에 연결된 `viewDidAppear`에서 다른 modal이 없을 때만 표시한다. `OnboardingManager`의 안내 revision(현재 4)은 앱 patch 버전과 별도로 관리하며 기존 UserDefaults `onboarding_shown_version`을 유지한다. 최초 설치는 프레임 데이터·기술 영상·메모·`TK8 Pro` iCloud 메모 동기화 4개 카드를 보여주고, 이전 안내를 본 재방문자는 `TK8 Pro` iCloud 메모 동기화와 자동 로컬 복구 지점 2개 카드만 본다. UIKit 기본 page sheet의 scroll 콘텐츠와 고정 확인 버튼을 사용하며 추가 등장 애니메이션은 없다. 표시 중 재진입을 차단하고 버튼 종료 또는 완료된 시트 드래그 종료 후에만 revision을 저장한다. 취소된 드래그나 표시 전에 앱을 종료한 경우에는 확인한 것으로 기록하지 않는다. 안내 표시를 시작한 다음에 하위 화면의 광고 생명주기를 실행해 UMP와 동시에 modal을 열지 않으며, 종료 콜백은 한 번만 처리한다.

### 광고 제거 결제와 권한

`DIContainer`가 `StoreKitAdRemovalStore`를 주입한 단일 `AdRemovalPurchaseService`를 만들고 공통 광고 서비스와 `SettingsPurchaseViewModel`에 공유한다. StoreKit 어댑터는 상품 현지 표시가, 숫자 가격, 통화 표시 형식과 스토어를 함께 반환한다. 상품 조회 앞뒤에 스토어가 바뀌면 응답을 폐기하고 스토어 변경 이벤트가 들어오면 진행 중인 가격 요청을 취소해 새로 조회한다. 설정 ViewController는 UIKit binding과 Apple 환불 경로를 담당한다.

`SettingViewController`는 단일 광고 제거 행에서 UIKit `PurchaseNoticeViewController`를 push한다. 같은 `SettingsPurchaseViewModel`을 구독하는 구매 화면은 짧은 혜택 설명·1회 결제 조건·StoreKit 현지 가격의 구매 버튼을 우선 표시하고 구매 복원과 상세 안내를 보조 액션으로 제공한다. 구매자는 완료 상태를 표시하며 구매 버튼을 숨긴다. ViewModel의 `isPreparing`은 가격/권한 조회 중임을 구분하고 조회 완료 후 실패 상태에만 재확인을 제공한다.

`PurchaseInformationViewController`는 구매 화면의 ‘구매·환불 안내’에서 push하는 별도 화면으로, 기존 제공 범위·구매 적용·복원·환불·소비자 권리와 약관·문의 링크를 섹션별로 제공한다. 두 화면의 스크롤·문구·버튼 스타일은 기능 내부 `PurchaseScreenLayout`이 공유한다. 구매 안내는 구매 후에도 열 수 있다. 구매/설정 화면 중 활성 화면이 구매 결과 alert를 표시하고, 상세 안내 중 도착한 메시지는 구매 화면 복귀 시 처리한다. 개발자 문의는 DI가 전달한 callback으로 한국어/영어 지원 웹페이지를 연다. 설정의 문제 신고는 SwiftUI 문의 입력 시트를 열고, 본문이 있을 때 앱 안에서 메일 작성 화면으로 이어진다. 메일 작성이 불가능하면 지원 페이지를 안내한다. 구매 안내가 자체 EULA를 만들거나 법정 권리 포기 동의를 수집하지 않는다.

가격을 처음 가져오는 동안 메인 안내와 설정에서 서로 다른 ViewModel이 생성될 수 있다. 공유 `AdRemovalPurchaseService.loadProduct()`는 진행 중인 product task를 모든 호출자가 함께 기다리게 해, 다른 화면이 조회 중인 상태를 가격 조회 실패로 해석하지 않도록 한다. 구매/권한 조회의 기존 검증 계약은 유지한다.

상품 ID는 `remove_ad`, 비소모품, 가족 공유 OFF다. 가격은 StoreKit `Product.displayPrice`를 사용한다. 서비스 생성 시 `Transaction.updates` 감시와 `unfinished` 처리, 초기 `currentEntitlements` 조회를 시작하고 앱 복귀에서 다시 조회한다. 권한은 `checking/unknown/notPurchased/adFree`로 나뉜다. 초기 checking 동안만 광고를 보류한다. 검증/권한 확인 실패인 unknown과 정상 조회상 미구매 notPurchased는 기존 Remote Config·UMP 조건으로 광고를 허용하고, 검증된 adFree에서 광고를 제거한다. unknown은 재구매를 계속 차단한다. 로컬 검증된 구매는 오프라인에도 유지되며 최신 환불은 연결 이후 반영될 수 있다. UserDefaults/Core Data에 구매 증거를 저장하지 않는다.

구매는 검증된 대상 비소모품 거래에서만 권한을 부여하고 광고 제거 후 `finish`한다. 취소·pending·오류는 성공으로 취급하지 않고 중복 요청을 막는다. 검증된 완료 업데이트는 즉시 권한을 부여하고, 환불 업데이트는 전체 현재 권한을 재조회해 오래된 환불이 새 구매를 회수하지 않게 한다. 갱신 세대 번호로 오래된 초기 조회가 새 구매 권한을 덮어쓰지 못하게 한다. 복원 버튼만 `AppStore.sync`로 강제 동기화하고 구매 있음/없음/실패를 구분한다. 동기화 실패로 이미 검증된 구매를 지우지 않는다. 확인 실패에는 무한 재시도 없이 앱 복귀·거래 갱신·설정 재확인을 사용한다.

검증 실패는 `AdRemovalVerificationFailure`의 거래 ID·오류 종류로 보존한다. StoreKit adapter가 `AdRemovalVerificationRecovery`를 통해 동일 거래를 `Transaction.latest(for:)`로 자동 한 번 재조회하며 동시 구매/updates 조회를 합친다. 재조회 실패·빈 결과·다른 ID는 미구매로 확정하지 않고 `unknown`을 유지한다. 미해결 거래는 finish하지 않으며 원문·거래 ID를 Analytics에 전송하지 않는다. 초기/foreground/화면 재확인/사용자 복원에서 각 미해결 거래를 한 번씩 다시 조회할 수 있다. 새 verified 갱신은 늦은 실패보다 우선한다. `AdRemovalStore.verificationFailure`가 진단을 서비스 상태로 전달하고, `finishVerifiedTransactions()`는 권한 적용 후 재조회로 검증된 거래를 종료한다. ViewModel은 구체적인 StoreKit에 의존하지 않고 구매 확인 실패 안내와 재구매 차단을 유지한다.

광고 서비스는 Remote Config의 `enabled`와 구매의 `allowsAds`를 분리해 유효 광고 허용 상태와 `prepare()` 모두에 결합한다. 배너 Host·네이티브 로더가 이 공통 상태를 구독한다. OFF 시 기존 광고·공간·SDK 로더·prepare 대기 placement를 제거하고 늦은 콜백은 무시한다. ON 시 아직 UMP 판정이 없다면 준비를 재시작한다.

로컬 StoreKit fixture는 `Services/Purchases/AdRemoval.storekit`이며 `TK8 StoreKit Test`의 Run에만 연결한다. 일반 scheme·Release 실행에는 로컬 결제 시뮬레이션을 켜지 않는다. `AdRemovalPurchaseTests`는 protocol stub으로 실패·중복·조회 경쟁·광고 차단을 검증하고 `AdRemovalStoreKitTests`는 StoreKit Testing으로 상품·권한·환불을 확인한다. 실제 Sandbox/TestFlight의 재설치/다른 기기 복원·실제 결제는 별도 출시 검증이다. 결제 Analytics 이벤트는 추가하지 않는다.

### 2. 광고 표시와 원격 중단

`DIContainer`는 하나의 `BannerAdService`를 만들고 캐릭터·메모·설정 목록과 기술 영상 상세에 `ScreenAdHosting` 경계의 `BannerAdHost`를 주입한다. 2026-10-19 하단 네이티브 전환을 롤백하고 기존 배너 광고 단위와 adaptive banner를 복원했다. 기술 영상 상세의 contentSpacing 12pt와 공통 화면 생명주기 연결은 유지한다. Unity 배너 검증 scheme도 같은 Host를 사용하며 검증용 ID 선택은 서비스 설정이 담당한다. `NativeAdHost`와 해당 테스트는 보존하지만 운영 하단 조립에는 사용하지 않는다.

광고 로드 전·실패·원격 중단·광고 제거 구매 시 하단 공간을 접는다. 키보드·메모 편집·화면 이탈·백그라운드·폭 변경과 늦은 SDK 응답 처리는 기존 BannerAdHost 정책을 따른다. 메모 작성 화면에는 Host를 주입하지 않는다. 하단 노출·실패는 기존 배너 SDK callback과 배너 Analytics 이벤트로 기록한다.

기술표는 기존 `NativeMoveAdLoader`의 목록 카드 배치를 유지한다. 성공한 경우 네 번째 기술 카드 뒤부터 20개 간격으로 SDK 자산 카드를 넣는다. 화면 이탈 시 로더는 보유 광고·진행 중 요청·delegate를 비우고 snapshot에서 광고 카드를 제거한다. 필터 결과가 바뀌면 불필요한 위치와 로더도 정리한다. Debug는 Google 네이티브 테스트 ID를 사용하고, Release는 실제 App ID와 네이티브 광고 단위 ID가 모두 유효할 때만 요청한다. 위치별 요청 실패 시 빈 공간을 남기지 않는다.

`BannerAdService`는 Firebase Remote Config의 `admob_banner_enabled`가 `true`일 때만 UMP 동의 정보를 갱신한다. 온보딩과 UMP 화면이 닫힌 뒤 `AdTrackingAuthorization`이 앱 활성 상태에서 ATT 미결정(`notDetermined`)일 때만 시스템 권한을 요청하며, 결정 전에는 Google Mobile Ads SDK를 시작하지 않는다. 허용·거부·제한 상태는 iOS에서 조회하고 별도 UserDefaults 플래그는 저장하지 않는다. 동시 placement는 진행 중인 동의 task를 공유한다. 광고 준비 결과는 `AdPreparationResult`의 ready/unavailable/deferred로 구분한다. 화면 부재·미결정 ATT의 deferred는 방문 중 실패로 확정하지 않고, 배너·하단 네이티브 Host와 기술표 로더가 다음 활성화/표시 이벤트에서 재시도한다. 즉시 재귀 재시도는 하지 않는다. ATT가 결정되고 UMP `canRequestAds`가 true가 된 뒤 SDK를 시작한다. `AdRequestFactory`는 배너·하단 네이티브·기술표 네이티브 요청에 공통 적용하며, ATT 허용 시 UMP에 따르는 기본 요청으로 개인화 광고를 허용하고 그 외에는 `npa=1`로 비개인화 광고를 요청한다. ATT 허용만으로 UMP 동의를 대체하지 않는다. 앱 복귀에서 ATT 변경을 감지하면 기존 광고 허용 상태를 비우고 동의 경로를 다시 확인한다. 시스템 사용 목적 문구는 Info.plist와 한·영 `InfoPlist.xcstrings`에서 관리한다. 심사·운영 확인 절차는 [광고 개인정보와 ATT](ads-privacy.md)를 따른다. 설정 화면은 UMP가 요구할 때만 `광고 개인정보 설정` 항목을 표시한다. 앱이 foreground가 될 때 Remote Config를 다시 가져오고 real-time update를 구독한다. 응답 실패나 앱 ID·광고 단위 ID 미설정 시에는 광고를 끈 상태로 유지한다. Debug는 실제 App ID 설정 여부와 관계없이 Google 샘플 광고 단위를 사용하고 Remote Config·운영 UMP 설정과 독립적으로 테스트 광고를 요청하되 ATT 미결정 요청은 동일하게 적용한다. Release는 유효한 실제 ID가 제공되기 전에는 광고를 요청하지 않는다.

Unity Ads는 AdMob 배너의 bidding 소스로만 준비한다. LevelPlay 미디에이션 SDK는 사용하지 않는다. 앱 타깃에 공식 `UnityAdapterTarget` product를 연결하며 Google Mobile Ads 13.9 이상과 Unity adapter 4.20.1.0(SPM tag `4.20.100`), Unity Ads 4.20.1을 사용한다. 두 SDK는 `BannerAdService`가 Google SDK를 시작하기 직전에 Unity metadata를 설정하고, UMP가 허용한 기존 시작 경로에서만 초기화한다. `canRequestAds`를 개인 맞춤 광고 동의로 해석하지 않으며, 초기 도입은 Unity `privacy.consent=false`를 명시해 비개인화 광고를 사용한다. 일반 Debug 샘플 광고 및 명시적인 미디에이션 검증 경로에서 Unity adapter test mode를 켠다. 정적 어댑터의 Objective-C category를 포함하도록 앱 Debug/Release에 `$(inherited) -ObjC` 링크 설정을 유지한다. Unity Game ID와 배너 Placement ID는 AdMob 매핑에 두고 앱에 추가하지 않는다. 네이티브는 현재 Google 로더/뷰 경계를 유지한다. Unity의 공식 SKAdNetwork 목록은 앱 Info.plist에 병합한다. 계정 계약·매핑·app-ads.txt·UMP 파트너 등록·실제 Unity 테스트 광고와 배포 확인 전에는 운영 배너 그룹을 활성화하지 않는다. 상세 운영 절차와 미검증 범위는 [광고 미디에이션 설정](ads-mediation.md)에 기록한다.

`TK8 Unity Mediation Test`는 Debug 전용 `-TK8UnityMediationTest`와 `TK8_UNITY_TEST_BANNER_ID`로 별도 배너만 요청한다. 운영 배너·Google 샘플·다른 publisher ID·미설정 값은 검증 모드에서 거절하고 네이티브 요청은 끈다. Remote Config와 Firebase 초기화는 일반 Debug처럼 건너뛰지만 UMP는 우회하지 않는다. UMP 테스트 기기 ID/강제 EEA/선택 초기화, AdMob 테스트 기기 등록, Unity testMode와 설정의 광고 검사기 진입점을 제공한다. 실기기의 AdMob 테스트 기기 ID 환경변수가 없으면 배너 요청을 막는다. 기기 ID는 공유 scheme을 복제한 Shared OFF 개인용 `TK8 Unity Device Test (local)`의 Run 환경변수에서만 입력하고 공유 파일에는 저장하지 않는다. 개인용 scheme은 git-ignore된 `xcuserdata`에 있으며 UMP 선택 초기화는 최초 검증 뒤 끈다. Release는 검증 인자·환경변수를 읽지 않는다.


### 3. 분석 이벤트

화면·사용자 액션은 ViewController/SwiftUI 필터에서 `AnalyticsClient`에 타입화된 `TK8AnalyticsEvent`를 전달한다. Firebase SDK 호출과 파라미터 변환은 `Services/Analytics/AnalyticsClient.swift`에만 둔다. 검색은 UI 갱신을 지연시키지 않고, 실제 결과 snapshot 반영 뒤 `SearchAnalyticsTracker`가 검색 시도별 로컬 UUID로 오래된 완료를 거르고 500ms 디바운스와 동일 조건 중복 제거를 적용한다. 기술 목록 표시 이벤트는 snapshot 완료와 화면 노출을 모두 확인한다. 메모 저장은 완료 버튼을 누르거나 편집 화면의 pop이 완료되면 실행된다. `MemoComposeViewModel`은 `MemoViewModel`에서 쓰기 성공을 확인한 뒤 성공 이벤트를 기록하며, 빈 내용으로 종료·변경 없음·repository 오류를 별도 이벤트로 보낸다. 쓰기 이후 목록 재조회 실패는 저장 실패로 집계하지 않는다. 상세 이벤트 목록과 지표 분모/분자는 `docs/analytics-measurement.md`를 기준으로 한다.

### 4. 캐릭터 목록

1. `CharacterListViewController`가 `fetchCharacters()`를 요청한다.
2. `DefaultCharacterRepository`가 `Data/Repositories/FrameData/FrameDataCache`를 통해 Core Data를 먼저 조회한다. 캐시가 있으면 Repository가 DTO를 `Character`로 변환해 반환한다.
3. 캐시가 비었거나 읽기에 실패하면 Repository는 현재 캐시 세대를 기록하고 `SupabaseManager.fetchCharacter()`를 호출한다.
4. Repository가 원격 결과를 DTO로 변환해 공통 캐시 정책을 적용한다.
5. ViewModel이 기기 언어 기준으로 정렬하고 `@Published` 상태를 갱신한다.
6. ViewController가 Combine 구독을 통해 diffable data source snapshot을 적용한다.

### 5. 기술 목록과 필터

1. 캐릭터 선택 시 `DIContainer`가 해당 캐릭터용 `MoveListViewController`와 `DefaultMoveRepository`를 만든다.
2. Repository가 `FrameDataCache`를 통해 캐릭터 이름으로 캐시를 `sortOrder` 오름차순 조회하고 DTO를 `Move`로 변환한다.
3. 캐시가 비었으면 현재 캐시 세대를 기록하고, Supabase `move` 테이블에서 `character_name`으로 필터한 결과를 `sort_order` 순으로 가져온다. Repository가 원격 결과를 DTO로 변환해 공통 캐시 정책을 적용한다.
4. `MoveListViewModel`이 `TranslatorEngine`으로 표시 언어에 맞는 `LocalizedMove`를 병렬 생성한다.
5. 키워드, 섹션, 속성, 발동/가드 프레임 조건을 적용하고 섹션 및 `sortOrder` 기준으로 정렬한다.
6. UIKit collection view가 SwiftUI `MoveCell`을 `UIHostingConfiguration`으로 렌더링한다.

`DIContainer`는 캐릭터·기술 Repository에 하나의 `FrameDataCache`를 공유한다. 모듈은 응답이 도착하면 요청을 시작할 때 기록한 세대와 현재 세대를 비교한다. 세대가 바뀌었으면 Repository가 새 캐시를 읽어 반환한다. 같은 세대에서 교체가 진행 중이면 원격 결과를 반환하고 캐시 쓰기를 건너뛴다. 저장 실패 시 해당 쓰기로 추가된 캐릭터·기술을 제거하고 수정된 항목의 이전 값을 복구한 뒤 오류를 전달한다. 미저장 메모는 컨텍스트에 보존된다.

### 6. 기술 보조 영상

`DIContainer`가 프레임용 `DefaultMoveRepository`와 별도로 `DefaultMoveVideoRepository`를 조립한다. `MoveListViewModel`은 캐릭터 기술 화면이 나타날 때 `move_video`의 해당 캐릭터 활성 행을 요청하고, Supabase가 반환한 관계의 `move.id`로 메모리 연결을 만든다. metadata 오류는 기술 목록의 fetch 상태와 분리되어 있어 기존 기술표와 Core Data 흐름을 막지 않는다. 캐릭터 기술 목록을 떠나면 연결을 초기화한다. 영상 상세 카드는 UIKit custom presentation으로 목록 view를 뒤에 유지하며 같은 화면 방문으로 취급한다. 상세가 열려 있는 동안 목록 snapshot 갱신은 보류하고, 닫은 뒤 보류된 갱신을 적용하면서 원래 스크롤 offset을 복원한다. 원격 `public.move_video`에는 활성 연결 3,508건이 있다. 2026-09-28의 3,287건은 익명 역할의 읽기를 확인했고, 2026-09-30 추가 연결은 원격 전체 조회·로컬 매핑·R2 목록 일치와 Alisa·Armor King·Bob·Steve의 앱 공개 키 관계 조회를 확인했다. 최초 Steve Heat Burst의 실제 앱 재생은 사용자가 확인했으며, 다른 캐릭터의 앱 재생은 검증하지 않았다.

재생 아이콘은 metadata 완료 뒤 활성 연결이 있는 기술 행에만 표시한다. UIKit collection-view 선택 하나가 상세 확대와 재생을 시작하며, 광고 셀과 미연결 행은 동작하지 않는다. `MoveVideoPlayerViewController`는 `LocalizedMove` 전체를 받아 SwiftUI `MoveSummaryView`·`DescriptionView`를 기존 셀과 공유하고, 기술 정보 → 영상 → 설명 순서로 UIKit scroll view 안에 배치한다. 상세 내용만 세로 스크롤하며 X는 safe area 우측 상단에 고정한다. 영상 높이는 현재 `AVPlayerItem.presentationSize`의 원본 비율을 반영한다.

`MoveVideoCardTransition`은 선택 셀의 현재 위치를 조회해 고정 크기 상세 콘텐츠의 mask 영역을 확대/축소하고 원래 크기 셀 snapshot과 교차 fade하며, 왼쪽 화면 20pt 안에서 시작하는 오른쪽 수평 `UIPanGestureRecognizer`를 `UIPercentDrivenInteractiveTransition`에 연결한다. 상세 scroll view는 이 제스처가 실패한 뒤 스크롤을 인식하며, 목록 navigation의 interactive pop은 상세 동안 중단하고 닫힌 뒤 이전 상태로 복원한다. 영상 영역에서 시작하거나 세로/왼쪽으로 이동하는 드래그는 상세 닫기를 시작하지 않는다. 취소 시 상세와 재생을 유지하고 완료된 닫기에서만 재생 자원을 정리한다. Reduce Motion에서는 이동/스케일 대신 짧은 fade를 사용한다. iOS 17.0부터 같은 전환을 사용하며 UIKit 화면/SwiftUI 구성 요소 경계를 유지한다.

화면 범위의 `MoveVideoPlaybackSession`은 URL provider protocol 뒤의 공개/서명 URL을 탭 이후에만 요청한다. `AVQueuePlayer`와 `AVPlayerLooper`로 무음 반복 재생하며 AVKit의 재생·진행 바·전체 화면 컨트롤을 제공한다. 영상 전체 화면은 같은 player를 사용해 상세 복귀 시 재생 위치와 반복을 유지한다. 상세 닫기는 진행 중 URL task와 KVO/notification/looper/player를 정리하고, 새로 열면 새 session을 만든다. 앱 비활성화/잠금은 일시정지하며 복귀 후 자동 재개하지 않는다. URL 조회 중 비활성화된 경우에도 늦은 응답은 재생을 자동 시작하지 않으며, 닫기/재시도 뒤 오래된 응답은 request ID와 cancellation으로 거른다. 실패 시 상세 영상 영역에 오류·재시도를 표시한다.

영상 바이트의 원본과 전송처는 Cloudflare R2 Object Storage다. Supabase `move_video`는 기술표의 안정키와 R2 `object_key`를 잇는 매핑 metadata만 담당하며, Supabase Storage에는 영상이 없다. 앱의 `MOVE_VIDEO_BASE_URL`에는 공개 커스텀 도메인 `https://video.tk8moves.bid`가 설정된다. `move_video.object_key`는 유지하며 URL builder가 기본 주소와 객체 경로를 결합한다. 기존 개발용 `r2.dev` 주소로 최초 Heat Burst 재생을 사용자가 확인했으며, 2026-10-04 커스텀 도메인의 샘플 HTTPS 응답도 확인했다. 비공개 경로의 `move-video-url`은 R2 signed URL 발급을 위한 로컬 초안이며 원격에 배포되지 않았다.

`supabase/migrations/20260928065601_create_move_video.sql`은 2026-09-28 원격 적용한 schema와 같은 버전으로 보관한다. 이 테이블은 영상을 저장하지 않는다. `supabase/functions/move-video-url`은 R2 자격증명을 함수 secret으로만 사용하고 활성 mapping에 한해 Cloudflare R2 signed URL을 만드는 로컬 초안이다. 원격 Edge Function은 배포되지 않았으며, 원격 secret 설정 상태는 확인하지 않았다. 사용자가 개발용 공개 주소로 최초 영상을 재생했다. 2026-10-04 iOS 26.5 Simulator에서 커스텀 도메인을 사용하는 Steve Heat Burst 영상의 실제 재생과 진행 바를 확인했다. 실기기, 전체 연결 영상의 전수 재생과 운영 배포는 별도 검증 대상이다.

### 7. 캐릭터 이미지

`CharacterListViewModel`은 먼저 Asset Catalog에서 캐릭터 영문 이름과 같은 이미지를 찾는다. 로컬 에셋이 없으면 `Character.imageURL`의 HTTP(S) URL을 `ImageCacheManager`에 요청한다. 캐시는 `NSCache`, Caches 디렉터리, 네트워크 순으로 조회된다. 이미지 URL의 호스팅 제공자는 `character` 데이터가 소유하므로 앱 코드는 Supabase Storage 경로를 조합하지 않는다.

### 8. 메모, 백업, iCloud 동기화 및 로컬 복구 스냅샷

기본 메모 저장소는 기기 로컬 Core Data(`MemoEntity`)다. `MemoViewModel`은 `MemoRepository`를 통해 메모를 CRUD하고 최신 수정일 순으로 읽으며, `DefaultMemoRepository`가 `MemoEntity`로 매핑한다. 상세 화면의 `MemoComposeViewModel`은 읽기·편집 상태와 저장 결과를 관리한다. UIKit 상세 화면은 완료 시 쓰기 성공을 확인하고 읽기 모드로 전환하며, 부모 navigation controller에서 실제로 제거될 때 편집 중인 변경을 한 번 저장한다. 뒤로 가기 자동 저장이 실패하면 `MemoComposeViewModel`이 제목·본문 원문·캐릭터·고정 상태를 `MemoDraftStore`에 메모별로 보관한다. `DIContainer`가 장면 수명 동안 같은 저장소를 주입하므로 목록을 다시 만들어도 목록의 알림 또는 임시 메모 메뉴에서 입력을 복원할 수 있다. 기존 메모의 목록 행은 저장된 내용을 읽기 모드로 열고 임시 입력은 기존 UUID로 재시도한다. 최초 저장 이후의 실패 초안은 저장된 메모의 UUID로 관리한다. 편집 저장이나 해당 메모 삭제가 영속 저장소에서 성공하면 관련 임시 메모를 정리한다. 새 메모 저장 뒤 목록 조회가 실패하면 저장소가 반환한 메모를 목록에 반영한다. 메모 수정이 성공하면 저장소가 실제 수정 시각을 포함한 메모를 반환한다. 목록 ViewModel은 UUID로 해당 항목을 반영하고 수정 시각과 활성 검색 조건으로 목록을 다시 구성한다. 고정 상태만 변경할 때는 `updatedAt`을 유지하고 동기화용 `pinUpdatedAt`만 별도 갱신한다. Markdown 서식은 읽기 화면에서만 적용한다. 수동 `.tk8memos` export/import는 모든 사용자에게 무료로 제공되며, import는 UUID가 같은 메모 중 가져온 `updatedAt`이 더 최신인 항목만 갱신하고 실패 시 해당 작업의 삽입과 수정을 취소한다.

`TK8 Pro`(`remove_ad` 비소모품) 검증 권한(`.adFree`)이 확인되면 `DIContainer`가 조립한 공유 `MemoCloudSyncService`가 iOS 17 `CKSyncEngine`(`CloudKitMemoSyncTransport`, Private DB `iCloud.com.moongoon.TK8`, custom zone `MemoZone`, record type `Memo`)을 통해 Core Data `MemoEntity`만 양방향 자동 동기화한다(`CharacterEntity`/`MoveEntity`는 동기화 대상에서 제외). `TK8.entitlements`와 `Info.plist`의 `UIBackgroundModes: remote-notification`으로 Silent Push를 수신하며, 앱 foreground 복귀·로컬 편집/import·수동 `지금 동기화`로 fallback한다. 최초 동기화는 UUID Union 병합을 수행하고, 충돌 시 본문/제목/캐릭터는 `updatedAt` LWW, 핀 전용 변경은 `pinUpdatedAt` 필드 단위 LWW(`MemoCloudSyncMerge`)로 병합한다. `DefaultMemoRepository`는 메모 생성·수정·삭제·가져오기·복원과 V3의 `PendingMemoSyncEntity`(UUID별 마지막 저장 또는 삭제 작업)를 같은 Core Data 트랜잭션에 기록한다. 토글 OFF나 권한 잠금 중에 기록한 작업도 권한과 토글이 다시 활성화되면 전송한다. 과거 UserDefaults 대기 큐는 Core Data로 옮긴다. iCloud 계정 전환(`.switchAccounts`) 시 `stateSerialization`·`cloudSystemFields`·대기 큐를 초기화하고 새 계정과 재동기화한다. 원격 변경 도착 시 `MemoComposeViewController`가 편집 중이면 입력 중인 내용을 덮어쓰지 않고 보존하며, 저장 시 사용자가 직접 수정한 필드를 최신 원격 메모에 반영한다. 읽기 모드에서는 제목과 Markdown 본문을 갱신하거나 원격 삭제된 메모에서 목록으로 복귀한다. 환불(`.notPurchased`)·권한 미확인(`.unknown`/`.checking`)·설정 토글 OFF 시 동기화를 즉시 중단하며 로컬 Core Data와 iCloud 데이터를 자동 삭제하지 않는다.

`CKSyncEngineDelegate`는 각 원격 변경의 로컬 적용을 기다린 뒤 이벤트를 반환한다. 로컬 적용 또는 필수 복구 스냅샷 저장에 실패하면 서비스는 마지막 안전한 CloudKit 커서를 보존하고, 다음 동기화에서 새 엔진으로 해당 변경을 다시 받는다. 최초 동기화 스냅샷은 영향을 받는 메모가 캡처 시점과 일치할 때 재사용한다. `.zoneNotFound`, 일반 영역 삭제, 암호화 데이터 초기화에서는 오래된 레코드 메타데이터를 비우고 영역을 다시 만든 뒤 로컬 메모를 재전송한다. iOS 설정에서 iCloud 앱 데이터를 삭제한 경우(`.purged` 또는 `.userDeletedZone`), 서비스는 동기화를 끄고 커서와 레코드 메타데이터를 비운다. 로컬 메모를 보존하며 사용자가 설정에서 다시 켜야 업로드를 시작한다.

`FileMemoRecoverySnapshotStore`는 `MemoBackupCodec` 포맷으로 기기 로컬 `Application Support/MemoSyncSnapshots/`(`isExcludedFromBackup = true`, CloudKit 미업로드)에 ① 최초 동기화 직전(`before_initial_sync`), ② 원격 동기화가 기존 로컬 메모를 덮어쓰거나 삭제하기 직전(`before_remote_change`), ③ 복구 지점 복원 실행 직전(`before_restore`)에 자동 스냅샷을 저장하고 스냅샷 생성, 복구 지점 목록 조회, 앱 시작 시 30일 경과분과 최근 20개 초과분을 자동 정리한다. 인덱스를 읽거나 해석하지 못하면 복구 파일과 인덱스를 보존한다. 사용자는 `설정 → iCloud 메모 동기화 → 복구 지점`(`MemoRecoverySnapshotListViewController` → `MemoRecoverySnapshotDetailViewController`)에서 스냅샷 목록과 내부 메모를 미리 보고 개별 메모 복원 또는 전체 병합 복원을 실행할 수 있다. 복원은 스냅샷 이후 새로 작성된 메모를 보존하고, 복원된 메모의 `updatedAt`과 `pinUpdatedAt`을 현재 시각으로 갱신(기존 `cloudSystemFields` 유지)한 뒤 `MemoCloudSyncService.notifyMemosRestored`를 통해 목록 갱신과 iCloud 재동기화를 즉시 반영한다. 테스트 호스트(`XCTestConfigurationFilePath` 존재)에서는 `DIContainer`가 `NoOpMemoCloudSyncTransport`와 `NoOpMemoRecoverySnapshotStore`를 주입해 네트워크와 디스크 오염을 차단한다.

### 9. 프레임 데이터 운영 흐름

```text
비공개 Tekken8-Data-Ops/scripts/data/moves/<character>.csv
              |
              v
import_moves_to_supabase.py (기본 dry-run/검증)
              |
              | --apply --confirm-schema-ready
              v
Supabase move upsert
  key: (character_name, move_key)
  sort_order: CSV 행 순서로 계산
              |
              v
frame_data_version 증가
              |
              v
앱 시작 시 버전 비교 -> 전체 다운로드·검증 -> Core Data Character/Move 교체
```

비공개 `Tekken8-Data-Ops`의 `dashboard/server.py`는 Mac·Windows의 `127.0.0.1`에서만 열리는 로컬 운영 도구다. 브라우저에는 비밀키를 보내지 않고, 각 컴퓨터의 Git 무시 `.env.local` 자격증명을 서버 프로세스에서만 사용한다. 기술 CSV는 검증 후 원본 파일을 교체하고 백업하며, `move` 반영 전에 원격 행과 비교한다. 영상은 R2 전체 key 목록을 읽은 뒤 확정 JSON을 만들고, `move_video` 반영 전에 원격 연결과 비교한다. 기술표가 바뀐 경우에만 `frame_data_version.version_number`를 올린다. 앱의 Repository·캐시·영상 재생 경계는 이 도구로 변경되지 않는다.

세부 실행 절차와 안전장치는 비공개 [데이터 운영 저장소](https://github.com/MoonGoon72/Tekken8-Data-Ops)의 `docs/`를 따른다. `character` row와 이미지 asset/Storage 항목은 move CSV import가 자동 생성하지 않으므로 신규 캐릭터 추가 시 별도로 준비해야 한다.

## 테스트와 검증 경계

- `TK8Tests`: 모델 decoding/hash, command tokenization, 한/영 번역, 기술 필터, move-video URL 인코딩·매핑·늦은 metadata 응답, 영상 URL 취소/재시도·비활성화·player 유지·상세 작은 화면/Dynamic Type 레이아웃, 메모 CRUD와 백업 merge, `MemoCloudSyncTests`(권한 게이팅·최초 병합·충돌/핀 LWW·오프라인 삭제·계정 전환·편집 보호·import 연동), `MemoCloudSyncUITests`(설정·메모 메뉴 진입점/업셀·상태 문구·작은 화면 Dynamic Type), `MemoRecoverySnapshotTests`(자동 캡처·30일/20개 정리·개별/전체 병합 복원·CloudKit 재동기화·미리보기 UI), StoreKit `TK8 Pro` 권한·구매/복원/환불·광고 차단, Analytics 이벤트 계약·검색 디바운스·저장 판정, 배너 및 하단 네이티브 광고 정책·실패·늦은 SDK 응답·SDK 노출 중복 제거·작은 화면 레이아웃을 검증한다.
- `TK8UITests`: 시뮬레이터의 Debug 앱에서 메모 자동 저장 실패를 재현한다. 첫 쓰기를 거절하는 메모 저장소를 테스트 실행 인자로 주입하고 UIKit 알림의 실제 버튼 탭, 목록 복귀, 임시 메모 재진입을 확인한다. 실행에는 `TK8UITests` 공유 scheme을 사용한다.
- `SupabaseAPITests`: `Character.swift`, `Move.swift`, `SupabaseManageable.swift`, 버전 모델을 테스트 target의 파일 동기화 예외로 직접 포함하고 mock을 사용해 Supabase adapter 경계를 검증한다. 앱 모듈 import에 의존하지 않아 앱의 Firebase/기타 패키지 의존성이 경계 테스트에 전파되지 않는다.
- CI의 `swift.yml`은 `.swiftlint.yml` 기준 `final class` 정적 검사를 실행한 뒤 SPM 의존성을 해석하고 `Tekken8 Frame Data` scheme을 Simulator 대상으로 clean build한다. 현재 workflow에는 테스트 실행 단계가 별도로 없다. CodeRabbit도 같은 설정 파일을 참조하며, GitHub Actions에서 SwiftLint가 실행되면 CodeRabbit은 중복 실행을 생략한다.
- Xcode Cloud release workflow는 `main` 변경 시 Archive한다. `ci_scripts/ci_post_clone.sh`가 `CI_PRIMARY_REPOSITORY_PATH`의 실제 checkout 위치를 기준으로 workflow의 secret 환경변수 `API_KEY`, `SUPABASE_URL`를 추적되지 않는 `TK8/Secrets.xcconfig`에 원자적으로 기록한 뒤 Archive가 진행된다. 둘 중 하나라도 누락되면 스크립트가 실패해 잘못된 설정의 배포를 막는다. 기존 설정 파일이 있어도 최종 권한은 `600`으로 강제한다. `API_KEY`는 `sb_publishable_` key 또는 `role=anon` legacy JWT만 허용하며, secret/service-role key는 사용하지 않는다. Firebase Analytics 초기화에 필요한 `TK8/GoogleService-Info.plist`는 `FIREBASE_GOOGLE_SERVICE_INFO_PLIST_BASE64` secret environment variable을 post-clone 단계에서 Base64 복원한다. 복원 파일은 plist 문법과 `BUNDLE_ID=com.moongoon.TK8`을 검증하고 권한 `600`으로 원자적으로 교체한다. 따라서 Firebase configuration은 Git에 추적하지 않는다.
- Core Data 관련 테스트는 in-memory persistent store를 사용한다.
- 데이터 운영 저장소의 `scripts/tests/test_build_move_video_candidates.py`는 exact-match 후보 생성, 중복·미발견·소실 object 보고, 수동 confirmed/rejected 보존과 dry-run 무변경을 검증한다. 후보 생성기는 원격 DB나 R2에 연결하지 않는다.
- Analytics 콘솔의 실제 사용자 수·전환율·DebugView 수집 상태와 AdMob 수익·실제 재방문 지표는 로컬 테스트 범위에 포함하지 않는다. 앱 DebugView 점검 절차와 맞춤 정의 대상은 `docs/analytics-measurement.md`에 기록한다.

## 구조 변경 시 동기화 대상

다음 변경은 `AGENTS.md` 규칙에 따라 이 문서를 같은 작업에서 갱신해야 한다.

- 새 feature/module 추가, 폴더 이동, Xcode target 또는 scheme 변경
- ViewController/ViewModel/Repository 책임이나 의존 방향 변경
- `DIContainer`의 조립 방식 및 앱 시작/navigation 흐름 변경
- Supabase 테이블·Storage, Core Data model, UserDefaults key의 역할 변경
- 캐시 우선순위, 무효화 조건, notification 흐름 변경
- Analytics 모듈, 이벤트 계약, 수동 화면 추적 또는 Debug 수집 정책 변경
- 핵심 SPM 의존성, 최소 iOS 버전, UI 프레임워크 또는 테스트/CI 전략 변경
