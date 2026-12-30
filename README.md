# release-please 중앙 설정

내(`hwang-uno`) 모든 프로젝트의 릴리스 자동화를 한 곳에서 관리한다.
[release-please](https://github.com/googleapis/release-please)가 conventional commit을
읽어 버전 산정 → release PR 생성 → 머지 시 태그/릴리스/CHANGELOG를 만든다.

## 구조

| 경로 | 역할 |
|------|------|
| `.github/workflows/release-please.yml` | **재사용 워크플로(로직 1곳)**. 각 프로젝트가 호출한다. |
| `templates/release.yml` | 각 repo에 두는 **호출용** 워크플로(`.github/workflows/release.yml`) |
| `templates/release-please-config.json` | 단일 패키지용 설정 |
| `templates/release-please-config.monorepo.json` | 멀티언어 모노레포용 설정 |
| `templates/.release-please-manifest*.json` | 현재 버전 추적 파일 |
| `setup-release-please.sh` | 새 프로젝트 온보딩(템플릿 복사 + 머지 설정 + secret 주입) |

## 인증: GitHub App

릴리스 PR/태그가 **후속 워크플로(예: publish)를 트리거**할 수 있도록 App 토큰을 쓴다.
(기본 `GITHUB_TOKEN`으로 만든 이벤트는 다른 워크플로를 트리거하지 못함)

- Client ID는 민감정보가 아니므로 재사용 워크플로의 `client-id` 기본값에 박아둔다.
- **비밀키(PEM)만** 각 repo의 secret `RELEASE_PLEASE_APP_PRIVATE_KEY`로 주입한다.
  - 개인 계정은 조직 공유 secret이 없으므로 repo마다 1회 주입 필요(스크립트가 자동화).

### App 1회 생성

1. https://github.com/settings/apps/new
2. 권한(Repository permissions):
   - **Contents: Read and write**
   - **Pull requests: Read and write**
   - **Issues: Read and write**
3. "Where can this GitHub App be installed?" → **Only on this account**
4. 생성 후: **Client ID**를 재사용 워크플로의 `client-id` 기본값에 기입.
5. "Generate a private key" → 받은 `.pem`을 안전하게 보관(repo secret 주입에 사용).
6. **Install App** → 릴리스를 돌릴 repo들에 설치(All repositories 권장).

## 새 프로젝트에 적용

프로젝트 루트에서:

```bash
# 단일 패키지
curl -fsSL https://raw.githubusercontent.com/hwang-uno/.github/main/setup-release-please.sh \
  | bash -s -- --key ~/release-please-app.pem

# 멀티언어 모노레포
curl -fsSL https://raw.githubusercontent.com/hwang-uno/.github/main/setup-release-please.sh \
  | bash -s -- --key ~/release-please-app.pem --monorepo
```

생성된 `release-please-config.json` / `.release-please-manifest.json`을 프로젝트에 맞게
수정(release-type, packages, 초기 버전)한 뒤 커밋 → main에 push.

## 동작 흐름

1. main에 conventional commit이 쌓이면 release-please가 **release PR**을 연다(버전·CHANGELOG 미리보기).
2. 그 PR을 머지하면 → 태그 + GitHub Release 생성.
3. (App 토큰 덕분에) 태그 push가 publish 같은 후속 워크플로를 트리거할 수 있다.

## 머지 규칙

**squash-merge만 허용한다.** 커밋 제목은 PR 제목(`PR_TITLE`), 본문은 비움(`BLANK`)이며 온보딩 스크립트가 설정한다.

- PR 제목이 `type:`으로 시작하지 않으면 그 변경은 릴리스에서 조용히 누락된다.
- 본문을 비우는 이유: PR 본문을 넣으면 본문 속 `fix: ...` 같은 줄이 별도 변경으로 잡힌다.
- 호환되지 않는 변경은 제목에 `!`를 붙인다(`feat!: ...`).

# Cloudflare Pages 중앙 설정

정적 사이트를 같은 설정으로 Cloudflare Pages에 연결한다. 빌드는 GitHub에 설치한 Cloudflare 앱이 하므로 GitHub Actions 실행 시간을 쓰지 않고, 저장소에 비밀값을 넣지 않는다.

## 처음 한 번

1. https://github.com/settings/installations → **Cloudflare Workers and Pages** → Configure → Repository access에 저장소 추가. 새 사이트마다 추가한다.
2. Cloudflare API 토큰 생성. 권한은 아래 세 가지만 준다.
   - Account / **Cloudflare Pages: Edit**
   - Zone / **Zone: Read** (`hwang.uno`만)
   - Zone / **DNS: Edit** (`hwang.uno`만)
3. 토큰을 복사한 뒤 이 컴퓨터에 저장: `mkdir -p ~/.config/cloudflare && (umask 077; pbpaste > ~/.config/cloudflare/pages-token)`

## 사이트 연결

프로젝트 폴더에서 실행한다. 다시 실행하면 설정만 맞춘다.

```bash
gh api -H "Accept: application/vnd.github.raw" repos/hwang-uno/.github/contents/setup-cloudflare-pages.sh \
  | bash -s -- --name uno-design --domain design.hwang.uno \
    --build "bun run build" --output site/dist --env BUN_VERSION=1.5.0
```

- main이 바뀔 때만 배포한다. 다른 브랜치의 미리보기는 꺼서 머지 전 내용이 공개되지 않게 한다.
- 프로젝트가 다른 저장소에 연결되어 있거나 주소가 이미 다른 곳을 가리키면 바꾸지 않고 멈춘다.
- `--env`에는 비밀값을 넣지 않는다.
- 확인: `python3 tests/setup-cloudflare-pages.test.py`
