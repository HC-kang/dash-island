
## 설치

Apple Silicon Mac에서 macOS 13 이상을 사용해야 한다. 앱은 Apple Developer ID 없이 임시 서명(ad hoc)했다. Apple 공증을 받지 않아 처음 열 때 macOS가 실행을 차단할 수 있다.

1. [DashIsland-@VERSION@.dmg](https://github.com/@REPO@/releases/download/v@VERSION@/DashIsland-@VERSION@.dmg)를 받아 연다.
2. 이전 버전이 실행 중이면 Dash Island를 종료한다.
3. `DashIsland.app`을 Applications 폴더로 끌어 놓는다. [ZIP](https://github.com/@REPO@/releases/download/v@VERSION@/DashIsland-@VERSION@.zip)을 받았다면 압축을 풀고 같은 앱을 옮긴다.
4. 아래 방법으로 서명을 검사한 뒤 응용 프로그램 폴더에서 앱을 연다. 실행이 차단되면 [Apple의 안내](https://support.apple.com/ko-kr/102445)를 읽고 출처와 파일을 신뢰할 때만 열어야 한다.

화면 상단 중앙에 포인터를 올리고 「계정 추가」를 누른다. [설치와 첫 사용](https://github.com/@REPO@/blob/v@VERSION@/README.md#설치)에서 로그인과 선택 사항인 호출 기록 수집 방법을 볼 수 있다.

## 파일과 서명 검증

다운로드한 파일의 SHA-256을 [SHA256SUMS](https://github.com/@REPO@/releases/download/v@VERSION@/SHA256SUMS)에서 같은 이름 옆의 값과 비교한다. 다음 명령으로 설치한 앱의 서명과 CDHash(서명한 코드의 해시)를 검사한다.

```bash
codesign --verify --deep --strict /Applications/DashIsland.app &&
  codesign -dvvv /Applications/DashIsland.app 2>&1 | grep '^CDHash='
```

`CDHash=@CDHASH@`

서명 검사에 실패하거나 값이 다르면 앱을 열면 안 된다. 해시는 배포 파일과 일치하는지 보여 준다. 임시 서명으로는 개발자의 신원을 확인할 수 없다.
