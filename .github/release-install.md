
## 설치

Apple Silicon Mac에서 macOS 13 이상을 사용해야 한다. 앱과 DMG는 Developer ID로 서명하고 Apple의 공증을 받았다.

1. [DashIsland-@VERSION@.dmg](https://github.com/@REPO@/releases/download/v@VERSION@/DashIsland-@VERSION@.dmg)를 받아 연다.
2. 이전 버전이 실행 중이면 Dash Island를 종료한다.
3. `DashIsland.app`을 Applications 폴더로 끌어 놓는다. [ZIP](https://github.com/@REPO@/releases/download/v@VERSION@/DashIsland-@VERSION@.zip)을 받았다면 압축을 풀고 같은 앱을 옮긴다.
4. 응용 프로그램 폴더에서 앱을 연다. macOS가 인터넷에서 받은 앱을 열지 물으면 「열기」를 누른다. 개발자를 확인할 수 없다고 하거나 실행을 차단하면 앱을 열지 말고 아래 방법으로 검증한다.

화면 상단 중앙에 포인터를 올리고 「계정 추가」를 누른다. [설치와 첫 사용](https://github.com/@REPO@/blob/v@VERSION@/README.md#설치)에서 로그인과 선택 사항인 호출 기록 수집 방법을 볼 수 있다.

## 파일과 서명 검증

다운로드한 파일의 SHA-256을 [SHA256SUMS](https://github.com/@REPO@/releases/download/v@VERSION@/SHA256SUMS)에서 같은 이름 옆의 값과 비교한다. 다음 명령으로 설치한 앱의 공증, 서명과 CDHash(서명한 코드의 해시)를 검사한다.

```bash
spctl --assess --verbose=2 /Applications/DashIsland.app
codesign --verify --deep --strict /Applications/DashIsland.app &&
  codesign -dvvv /Applications/DashIsland.app 2>&1 | grep -E '^(CDHash|TeamIdentifier)='
```

`spctl`은 `source=Notarized Developer ID`와 `origin=Developer ID Application: Heechan Kang (MVVNA3B434)`를 표시해야 한다. `codesign`은 아래 두 값을 표시해야 한다.

`CDHash=@CDHASH@`

`TeamIdentifier=MVVNA3B434`

검사에 실패하거나 값이 다르면 앱을 열면 안 된다.
