# Dash Island

Mac 화면 상단에서 Claude, Codex, Grok, Antigravity의 계정별 사용량과 한도 초기화 시각을 확인한다. 작업 시간을 고르면 대시보드에서 어느 계정에 여유가 있는지 비교할 수 있다.

<a id="english"></a>
[DMG 받기](https://github.com/HC-kang/dash-island/releases/download/v0.2.1/DashIsland-0.2.1.dmg) | [최신 릴리즈](https://github.com/HC-kang/dash-island/releases/latest) | [사용 안내](docs/guide.md) | [English](README.en.md)

![노치에 표시된 가상 계정 다섯 개의 사용률과 초기화 시각](docs/images/notch-ko.png)

<a id="한국어"></a>
## 설치

Apple Silicon Mac과 macOS 13 이상이 필요하다. 설치판에는 대시보드가 포함돼 있다. Xcode나 Rust를 따로 설치하지 않아도 된다.

1. [최신 릴리즈](https://github.com/HC-kang/dash-island/releases/latest)에서 확장자가 `.dmg`인 파일을 받아 연다.
2. 이전 버전을 사용 중이면 Dash Island를 종료한다.
3. `DashIsland.app`을 Applications 폴더로 끌어 놓는다. 업데이트할 때는 기존 앱을 교체한다.
4. DMG를 추출하고 응용 프로그램 폴더에서 Dash Island를 연다. 앱은 Dock에 아이콘을 표시하지 않는다.

**첫 실행 경고**

앱과 DMG는 Developer ID로 서명하고 Apple의 공증을 받았다. 처음 열 때 macOS가 인터넷에서 받은 앱을 열지 물으면 「열기」를 누른다. macOS가 개발자를 확인할 수 없다고 하거나 실행을 차단하면 앱을 열지 말고 [파일과 서명을 검증](#파일과-서명-검증)한다.

## 첫 사용

1. 화면 상단 중앙에 포인터를 올린다. 노치가 없는 화면에서도 같은 위치에서 앱이 펼쳐진다.
2. 로그인 없이 둘러보려면 「예시 보기」를 누른다. 실제 한도를 조회하려면 「계정 추가」에서 서비스를 고르고 로그인한다.
3. 계정을 누르면 사용량과 초기화 시각이 열린다. 격자 아이콘을 누르면 대시보드가 열린다.
4. 개인과 회사에 계정을 나눠 두면 위로 스크롤해 개인을, 아래로 스크롤해 회사를 볼 수 있다. 카드 위아래의 화살표 옆에 이동할 그룹 이름이 보인다. 모든 계정을 보려면 격자 아이콘을 우클릭하고 「전체 그룹」을 고른다.

계정을 추가하려면 사용할 서비스의 명령줄 도구(CLI)를 설치해야 한다.

| 서비스 | 실행 명령 |
| --- | --- |
| Claude Code | `claude` |
| Codex | `codex` |
| Grok | `grok` |
| Antigravity | `agy` |

최대 20개 계정을 등록할 수 있다. 노치에는 한 번에 최대 5개가 보인다. 나머지 계정은 가로로 스크롤해 본다.

## 대시보드

![가상 계정의 90분 작업 예측, 한도별 사용률과 주간 추이](docs/images/overview-ko.png)

- **계정**에서 한도를 고르면 사용 추이와 예상 소진 시각을 볼 수 있다. 기록이 부족하면 예측을 보류한다.
- **그룹 사용량**에서 그래프의 막대를 누르면 그 시간대의 계정별, 모델별 사용량을 볼 수 있다. [예시 화면](docs/images/group-usage-ko.png)에서 프로젝트별 내역과 CSV 저장 위치를 볼 수 있다.
- **작업 배치**에서 20분, 90분, 180분 중 하나를 고르면 그룹별로 작업에 쓸 계정을 제안한다. 앱이 계정을 자동으로 바꾸지는 않는다.

화면 예시에는 가상 계정과 가상 사용 기록을 썼다. 예측은 최근 사용 속도에 따라 달라진다. API 요금 기준 환산액은 실제 청구액과 다를 수 있다.

## 계정과 호출 기록

계정 정보는 `~/Library/Application Support/DashIsland/`에 저장한다. 앱을 교체해도 이 폴더는 유지된다.

- Claude는 브라우저 로그인이 필요하다. 인증 갱신이 실패하면 앱이 갱신을 위해 Claude CLI로 짧은 모델 요청을 보낼 수 있다.
- Claude와 Codex의 계정별 토큰 사용량을 보려면 Python 3.11 이상을 설치하고 계정 상세에서 「추적 연결」을 누른다. 이 기능은 CLI 설정을 바꾸고 Mac에서 수집기를 실행한다. 한도만 조회할 때는 연결하지 않아도 된다.
- **리셋권을 사용하면 되돌릴 수 없다.** 계정 상세에서 「사용」을 누르고 확인하면 리셋권 한 개를 쓴다.

[사용 안내](docs/guide.md)에서 로그인, 호출 기록 수집과 해제, 저장 위치, 외부 통신을 설명한다. Orca 연동은 [별도 안내](docs/notes/orca-preflight.md)를 참고한다.

## 파일과 서명 검증

[릴리즈](https://github.com/HC-kang/dash-island/releases/latest)에서 받은 DMG 또는 ZIP과 같은 버전의 `SHA256SUMS`를 한 폴더에 둔다. 터미널에서 그 폴더로 이동한 뒤 아래 명령을 실행한다.

```bash
shasum -a 256 -c --ignore-missing SHA256SUMS
spctl --assess --verbose=2 /Applications/DashIsland.app
codesign --verify --deep --strict /Applications/DashIsland.app &&
  codesign -dvvv /Applications/DashIsland.app 2>&1 | grep -E '^(CDHash|TeamIdentifier)='
```

1. `shasum`은 받은 파일 이름 옆에 `OK`를 표시해야 한다.
2. `spctl`은 `source=Notarized Developer ID`와 `origin=Developer ID Application: Heechan Kang (MVVNA3B434)`를 표시해야 한다.
3. `codesign`은 `TeamIdentifier=MVVNA3B434`를 표시해야 한다. `CDHash`(서명한 코드의 해시)는 같은 릴리즈에 적힌 값과 같아야 한다.

**검사에 실패하거나 값이 다르면 앱을 열면 안 된다.** v0.2.1까지는 임시 서명(ad hoc)했으므로 2번과 3번의 개발자 정보가 나오지 않는다.

## 소스에서 빌드

Xcode Command Line Tools, Rust와 Cargo가 필요하다. 저장소 루트에서 빌드하면 `build/`를 다시 만든다.

```bash
git clone https://github.com/HC-kang/dash-island.git
cd dash-island
./build.sh
open build/DashIsland.app
```

[빌드와 배포 검사](docs/development.md) | [변경 이력](CHANGELOG.md) | [MIT 라이선스](LICENSE) | [외부 코드와 상표](THIRD_PARTY_NOTICES.md)
