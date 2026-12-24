# Changelog

버전은 [VERSION](VERSION)에 기록한다. 관리자의 Mac에서 `scripts/release.sh`를 실행하면 서명과 공증을 거친 DMG, ZIP, SHA256SUMS를 게시한다.

## [0.2.2] - 2026-12-25

앱과 DMG를 Developer ID로 서명하고 Apple의 공증을 받는다. 처음 열 때 macOS가 실행을 차단하지 않는다.

- 받은 앱의 개발자를 `spctl`과 `codesign`으로 확인할 수 있다. 확인 방법은 README의 「파일과 서명 검증」에 있다.
- 계정, 설정과 사용 기록은 그대로 유지된다. 이미 연결한 수집기도 다시 연결하지 않아도 된다.

## [0.2.1] - 2026-12-19

계정을 두 그룹 이상에 나눠 두면 아일랜드를 접거나 펼친 상태에서 표시할 그룹을 바꿀 수 있다. 기본 그룹에서는 위로 스크롤하면 「개인」이 보이고 아래로 스크롤하면 「회사」가 보인다. 로그인과 터미널에서 사용하는 계정은 그대로 유지된다.

- 카드 위아래의 화살표 옆에 이동할 그룹 이름이 보인다. 계정이 없는 그룹은 건너뛴다. 첫 그룹과 마지막 그룹에서는 이동할 수 있는 방향만 보인다.
- 아일랜드를 펼친 상태에서 그룹을 바꾸면 그룹 이름과 계정 카드가 함께 위아래로 움직인다. 접은 상태에서는 현재 그룹과 이동할 수 있는 그룹이 노치 아래에 잠깐 보인다. macOS에서 「동작 줄이기」나 저전력 모드를 켜면 애니메이션을 생략한다.
- 트랙패드에서는 세로 이동이 64pt 이상이고 가로 이동의 3배 이상일 때 한 번만 전환한다. 손을 뗀 뒤 관성으로 스크롤이 이어져도 그룹은 바뀌지 않는다.
- 좌우로 스크롤하면 같은 그룹의 다른 계정이 보인다. 좌우 이동을 시작한 뒤에는 손을 뗄 때까지 그룹이 바뀌지 않는다.
- 마우스 휠로 그룹을 바꾸려면 같은 방향으로 연달아 세 칸 돌린다.
- 모든 계정을 보려면 아일랜드를 펼치고 격자 아이콘을 우클릭한 뒤 「전체 그룹」을 고른다.

## [0.2.0] - 2026-12-18

노치에서 여러 계정의 한도를 보고 대시보드에서 작업 시간을 고르면 남은 한도를 비교할 수 있다. 이번 버전부터 DMG와 ZIP으로 같은 앱을 배포한다.

### 대시보드

- 펼친 노치에서 격자 아이콘을 누르면 대시보드가 열린다. 아이콘을 우클릭하면 그룹을 바꿀 수 있다.
- 계정 상세의 7일 그래프에서 한도별 추이와 시점별 사용률을 함께 볼 수 있다.
- 「작업 배치」에서 20분, 90분, 180분 중 하나를 고르면 최근 사용 속도와 과거 최대 사용량을 따로 비교할 수 있다. 앱은 계정을 자동으로 바꾸지 않는다.
- 「그룹 사용량」에서 시간대를 선택하면 계정별, 모델별 사용량과 연결된 Orca 프로젝트를 볼 수 있다. CSV에는 API 요금 기준 환산액이 들어간다. 실제 청구액과 다를 수 있다.

### 알림과 수집기

- 사용 중인 Claude, Codex 계정에서 사용률이 계속 오르면 예상 소진 시각보다 최대 45분 일찍 경고할 수 있다. 소진까지 20분 이내로 남으면 대체 계정을 점검한다.
- 로컬 호출 수집기에 Rust 실행 파일을 포함했다. 실행에 실패하면 Python 수집기를 사용할 수 있다. 이미 추적을 연결했다면 앱이 이전 수집기를 갱신한다. 처음 연결할 때는 사용자가 「추적 연결」을 눌러야 한다.
- Python 수집기가 시작할 때 호스트 이름을 조회하느라 첫 요청을 늦게 받던 문제를 고쳤다.
- Mission Control을 열면 노치가 가상 데스크톱 목록을 가리지 않도록 앱이 노치를 숨긴다.

## [0.1.0] - 2026-09-28

### Added
- Korean UI. Dates and weekdays follow the UI language.
- Detail panel: a 7-day usage trend with day lines, a 0/50/100% scale and a hover readout; costs in KRW (≈₩, daily rate from open.er-api.com, fetched only when KRW is selected).
- Limit resets for Codex and Claude: the count in the hover card and the detail panel, and **Use** behind a confirmation.
- The app updates an outdated usage collector by itself; a first connection is one button.
- At a glance: the rim turns amber at 80% and red at 95% or when an account needs sign-in. The expanded island shows the worst account (for example `Dev wk 100%`) and its reset countdown beside the notch; on displays without a notch the compact island shows them too (Preferences: Auto / Always / Never).
- Optional total across accounts of chosen vendors (for example `212/500%`), using each account's shortest window unless a longer one is nearly full.
- macOS notifications at 80% and 95%, after a window resets, and when an account needs sign-in (once per crossing; Preferences toggle).
- Run-out ETA in the hover card and the detail panel.
- Detail panel: collector health line (the app connects or updates the collector), vendor incident banner from the status page, and a chevron cue when more content is below.
- `status.json` in Application Support for scripts (sketchybar, tmux, Raycast).
- Move Left / Move Right in the widget menu and VoiceOver actions for every account action.
- App icon.
- Internal file log with levels and categories (`scripts/logs.sh`).

### Changed
- Vendor marks share one tone with the gauge palette.
- Hover tips appear after a short dwell and glide between widgets; the detail panel fades in and out; the expanded island's rim and shadow fade in after the body grows; gauges sweep to new readings.
- One wording for re-authentication: "Sign in again" / "needs sign-in".
- Titles, percent signs, and captions are larger and easier to read on 1x displays; the burn needle is grey at rest.
- The detail panel follows the Used / Remaining preference.
- Idle animations pause when the island is compact, hidden, in Low Power Mode, or with Reduce Motion; idle CPU dropped from about 6% to near 0%.
- Hovering expands after a short dwell and no longer takes keyboard focus.

### Fixed
- Two refreshes of the same account folder no longer race; a token file that the CLI rotated meanwhile is adopted.
- Clicking a widget while the app was inactive no longer closes and reopens its detail panel.
- Preferences scroll on short screens; dialogs grow to fit long messages.
- Adding an Antigravity account from a clean state now completes.
- Cancelling a login ends the CLI login process; a cancelled or failed reauthentication keeps the previous credentials.
- Token-server outages no longer show as "reconnect" or as a usage rate limit.
- A slow account no longer blocks updates of the others; network errors retry within minutes instead of 15.
- Local usage scanning no longer runs on the main thread.
- Credential folders are owner-only (0700 / 0600).
