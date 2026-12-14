---
name: project-structure
description: Tekken8 Frame Data iOS 앱의 Swift, Xcode 프로젝트, 테스트, 앱 구조를 변경할 때 사용하는 프로젝트 구조 하네스입니다.
---

# Project Structure Harness

TK8은 iOS 17.0+ 대상의 Swift 앱이다. UIKit 화면 위에 SwiftUI 셀과 필터 UI를 함께 쓰며, MVVM + Repository Pattern을 기본 구조로 둔다.

## 적용 범위

다음 파일이나 영역을 수정할 때 적용한다.

- `Tekken8 Frame Data/TK8/**/*.swift`
- `Tekken8 Frame Data/TK8Tests/**/*.swift`
- `Tekken8 Frame Data/SupabaseAPITests/**/*.swift`
- `Tekken8 Frame Data/TK8.xcodeproj/project.pbxproj`
- `Tekken8 Frame Data/TK8/Localizable.xcstrings`
- `Tekken8 Frame Data/TK8/Assets.xcassets/**`
- `.github/workflows/*.yml`

## 구조 원칙

- 앱 조립은 `TK8/App/DIContainer.swift`를 중심으로 유지한다.
- ViewController는 UIKit 생명주기, navigation, binding, data source 연결을 담당한다.
- ViewModel은 화면 상태와 사용자 액션을 다루며, 네트워크/Core Data 구현체를 직접 알지 않는다.
- Repository Protocol 뒤에 Supabase, Core Data, UserDefaults 구현을 둔다.
- DTO와 앱 모델 매핑은 Data/Repositories와 Data/Mapping 영역에 모은다.
- SwiftUI는 셀, 필터, 작은 구성 요소처럼 현재 구조와 맞는 범위에서 사용한다.
- 큰 화면 흐름을 바꿀 때는 README의 아키텍처/폴더 설명도 함께 갱신할지 확인한다.

## 데이터와 캐시

- 앱 시작 시 `VersionManager`가 서버 프레임 데이터 버전과 로컬 캐시 버전을 비교한다.
- 캐시가 유효하면 Core Data를 먼저 사용하고, 비어 있거나 오래되면 Supabase에서 다시 가져오는 흐름을 유지한다.
- 캐시 무효화, 캐릭터 목록 갱신, 메모 저장 흐름을 변경할 때는 Core Data 테스트나 수동 검증을 함께 고려한다.

## UI와 로컬라이징

- UIKit과 SwiftUI가 섞인 기존 스타일을 존중한다.
- 다국어 문구를 추가하면 `Localizable.xcstrings`를 갱신한다.
- 한국어/영어 표시 전환, 기기 언어 기준 정렬, 긴 기술명/커맨드 표시를 함께 확인한다.
- 화면 변경은 작은 기기, 다크 모드, Dynamic Type 영향이 있는지 살핀다.

## 테스트 기준

변경 범위에 맞춰 다음 테스트를 우선 확인한다.

- 번역/커맨드: `KRToENTranslatorTests`, `CommandTokenizeTests`
- 기술 검색/필터: `MoveListFilteringTests`
- 메모/Core Data: `MemoTests`, `MemoBackupTests`
- Supabase 경계: `SupabaseAPITests`

사용 가능한 시뮬레이터 이름이 다를 수 있으므로, 필요하면 `xcrun simctl list devices available`로 확인한다.

```bash
xcodebuild test \
  -project "Tekken8 Frame Data/TK8.xcodeproj" \
  -scheme TK8Tests \
  -destination 'platform=iOS Simulator,name=iPhone 16'
```

빌드만 빠르게 확인할 때는 다음 명령을 사용한다.

```bash
xcodebuild clean build \
  -project "Tekken8 Frame Data/TK8.xcodeproj" \
  -scheme "Tekken8 Frame Data" \
  -destination "generic/platform=iOS Simulator"
```

## Secret 관리

- `GoogleService-Info.plist`, `Secrets.xcconfig`, Supabase key, `.env.local`은 커밋하지 않는다.
- CI나 로컬 설정 파일을 변경할 때 secret 값이 diff에 섞이지 않았는지 확인한다.
- 앱 코드에는 service role key를 넣지 않는다.
