# Dash Island 빌드와 배포 검사

일반 빌드는 `build/`를 다시 만든다. 이 경로의 앱을 실행 중이면 배포판을 만들 때 `./build.sh --release`를 사용한다. 이 명령은 같은 기본 앱을 별도 경로인 `build-release/`에 빌드한다.

## 준비

Apple Silicon Mac에 Xcode Command Line Tools, Rust, Cargo, Python 3.11 이상을 설치한다. `swiftc`가 없으면 `xcode-select --install`을 실행한다. Orca 연동 검사는 Node.js를 사용한다.

GitHub의 검사는 `macos-26` 환경에서 실행한다. 빌드 도구 버전은 작업 로그에 기록한다. 배포판은 서명 키가 있는 관리자의 Mac에서 만든다. 앱과 수집기의 최소 실행 버전은 macOS 13이다.

일반 빌드는 Rust 수집기와 Python 실행 스크립트를 포함한다. Cargo 없이 개발하려면 `DASHISLAND_PYTHON_ONLY=1 ./build.sh`를 사용한다. 이 빌드는 릴리즈에 사용할 수 없다.

## 앱과 수집기 검사

저장소 루트에서 한 번에 한 명령씩 실행한다. 일반 빌드는 테스트 실행 파일이 들어 있는 `build/`를 지우므로 테스트와 빌드를 동시에 실행하면 안 된다.

```bash
scripts/run-tests.sh
python3 -B scripts/test-usage-collector.py
python3 -B scripts/test-orca-brief.py
node scripts/check-orca-guard.mjs
./build.sh --release
python3 -B scripts/test-rust-collector.py
scripts/package.sh
```

`scripts/package.sh`는 현재 커밋에서 빌드한 앱을 사용한다. 추적 중인 파일을 수정한 상태에서 빌드하면 앱의 커밋에 `+dirty`가 붙어 패키지 검사가 실패한다. 배포판은 작업 내용을 커밋한 뒤 다시 빌드해야 한다.

- **DMG**의 Finder 배경은 `scripts/dmg/background.swift`가 일반 해상도와 Retina 해상도로 그린다. 파일 이름 뒤의 배경과 검정, 흰색 글자의 명암비가 4대 1 미만이면 중단한다. `scripts/dmg/settings.py`에서 아이콘 위치를 바꾸면 배경의 눈금 위치도 맞춰야 한다.
- **서명**은 환경 변수로 정한다. `SIGN_IDENTITY`가 없으면 `build.sh`가 임시 서명(ad hoc)한다. PR 검사는 이 방식을 쓴다. `SIGN_IDENTITY`를 주면 수집기, 앱 순서로 Developer ID 서명, hardened runtime, 시각 도장을 넣는다. `package.sh`에 `NOTARY_PROFILE`도 주면 앱과 DMG를 공증하고 공증 표를 붙인다.
- **ZIP과 DMG**는 같은 `DashIsland.app`을 사용한다. `scripts/verify-release.sh`가 파일 해시, 앱 서명, CDHash, 버전, 커밋, 실행 파일의 아키텍처, 수집기와 리소스를 검사한다.
- **설치 검사**는 DMG 안의 앱을 임시 Applications 폴더로 복사한다. 디스크 이미지를 분리한 뒤 빈 홈 폴더에서 앱을 실행한다. 검사 후에는 테스트용 앱을 종료하고 임시 파일을 지운다.

## 화면 검사

```bash
bash scripts/check-dashboard-navigation.sh
bash scripts/check-preview.sh "$(mktemp -d)"
bash build.sh --preview
bash scripts/verify-preview.sh
bash scripts/smoke-preview.sh
```

`check-preview.sh`는 가상 계정으로 한국어와 영어 화면을 그린다. README에는 결과 중 `notch`, `overview`, `group-usage`의 두 언어 이미지를 `docs/images/`에 복사해 쓴다. `bash scripts/check-widget-render.sh`는 가상 계정 창을 잠시 띄워 드래그를 검사한다.

단독 대시보드는 `bash build.sh --dashboard`로 빌드한다. `build-dashboard/DashIslandDashboard.app`을 열면 실행 중인 기본 앱의 대시보드를 열고 종료한다. 기본 앱이 꺼져 있으면 서비스에 로그인하지 않고 저장된 사용량과 이력을 15초마다 읽는다. 일반 설치판에서는 단독 대시보드를 빌드할 필요가 없다.

개발용 예시 계정을 표시하려면 일반 빌드를 종료한 뒤 `DASHISLAND_DEMO=1 DASHISLAND_DEMO_COUNT=5 open build/DashIsland.app`을 실행한다. 예시 계정은 1-20개까지 지정할 수 있다. 기본값은 3개다. 예시를 다 봤으면 앱을 종료한다. 일반 실행에는 예시 환경 변수를 넘기지 않는다.

## 로그와 자원 사용량

앱은 `~/Library/Application Support/DashIsland/logs/dashisland.log`와 macOS 통합 로그에 기록한다. 파일 로그는 2MB마다 교체하며 이전 파일 3개를 보관한다. 기본 로그 수준은 `info`다. `DASHISLAND_LOG` 환경 변수나 `defaults write dev.dashisland.DashIsland DashIsland.logLevel debug`로 수준을 바꾸고 앱을 다시 시작한다. `debug`, `info`, `warn`, `error`를 지원한다.

```bash
scripts/logs.sh
scripts/logs.sh -f fetch
log show --predicate 'subsystem == "dev.dashisland.DashIsland"'
```

실행 중인 앱은 `python3 scripts/measure-resources.py --seconds 60`으로 CPU와 물리 메모리 사용량을 측정한다. 메모리는 1초마다 측정하므로 짧은 순간의 최댓값을 놓칠 수 있다. 비교할 때는 계정 필터와 조회 기간을 맞춘다.

`bash scripts/check-memory-cycles.sh 100 > cycles.csv`는 작업 시간 막대를 처음 그릴 때 메모리가 100MiB 이상 늘면 중단한다. 별도 프로세스에서 대시보드의 계정과 그룹 차트를 번갈아 열고 가상 계정 20개가 있는 노치를 검사한다. 각 화면을 열 때와 닫을 때, 마지막으로 닫고 3초 뒤에 물리 메모리를 기록한다. 최댓값은 프로세스를 시작한 뒤부터 측정한다. 백그라운드 사용량 조회는 이 검사에 포함하지 않는다.

## 연결한 수집기 전환

이미 추적을 연결한 Mac에서 수집기만 바꿀 때 아래 명령을 사용한다. **전환하는 동안 수집기가 잠시 중단된다.** CLI 설정은 유지한다. 전환 후 수집기가 응답하지 않으면 스크립트가 이전 파일을 복구하고 수집기를 다시 시작한다.

```bash
cargo build --release --locked --manifest-path collector/Cargo.toml
python3 scripts/collector-runtime.py rust
```

Python 수집기로 돌아가려면 `python3 scripts/collector-runtime.py python`을 실행한다. 추적 해제 절차는 [사용 안내](guide.md#호출-기록-수집과-해제)를 참고한다.

## 릴리즈 게시

1. [VERSION](../VERSION)에 `X.Y.Z`를 기록한다. [CHANGELOG.md](../CHANGELOG.md)에 같은 버전의 제목과 변경 내용을 쓴다. 두 README의 DMG 링크도 새 버전으로 바꾼다.
2. 변경 내용을 `main`에 올리고 [빌드와 설치 검사](../.github/workflows/pr-checks.yml)가 통과했는지 확인한다.
3. 관리자의 Mac에서 작업 트리를 `origin/main`에 맞추고 `GH_TOKEN="$(gh auth token --user HC-kang)" scripts/release.sh`를 실행한다. 스크립트는 그 커밋을 임시 폴더에 새로 clone해서 검사, 빌드, 서명, 공증, 패키지 검증을 하고 태그와 릴리즈를 만든다. `git status`에 커밋하지 않은 변경이 보이면 중단한다. `--dry-run`을 붙이면 아무것도 공개하지 않고 `dist/`까지만 만든다.
4. [GitHub Releases](https://github.com/HC-kang/dash-island/releases)에서 같은 버전의 DMG, ZIP, `SHA256SUMS`를 다시 받는다. 태그가 가리키는 커밋에서 `scripts/verify-release.sh 다운로드폴더 CDHash값`을 실행한다. 두 번째 인수에는 릴리즈 본문의 `CDHash=` 뒤에 있는 값만 넣는다. 이 명령은 Developer ID 서명과 공증도 검사한다.

서명 키와 공증 자격 증명은 관리자의 Mac 키체인에만 둔다. CI, 파일, 로그에 남기면 안 된다. 공증 프로필의 이름은 `dash-island-notary`이고, `xcrun notarytool store-credentials dash-island-notary`로 넣는다. 태그를 직접 올려도 릴리즈는 생기지 않는다.

같은 커밋이라도 빌드 환경에 따라 서명 해시가 달라질 수 있다. 다운로드한 앱은 같은 릴리즈 본문에 게시한 값과 비교한다.

[초기 설계](superpowers/specs/2026-07-19-multi-vendor-usage-island-design.md) | [메모리 비교 실험](../experiments/resident/README.md) | [설치와 첫 사용](../README.md)
