#!/usr/bin/env bash
set -euo pipefail

# 정적 사이트를 Cloudflare Pages에 연결한다. 다시 실행하면 설정만 맞춘다.
#  1) GitHub 저장소와 연결된 Pages 프로젝트 생성(main만 배포, 미리보기 끔)
#  2) 사용자 지정 도메인 연결과 DNS 등록
#  3) 첫 배포 시작
# 준비할 것은 README의 "Cloudflare Pages" 참고.

API="${CLOUDFLARE_API_BASE:-https://api.cloudflare.com/client/v4}"
TOKEN_FILE="$HOME/.config/cloudflare/pages-token"
NAME="" DOMAIN="" BUILD="" OUTPUT="" ROOT="" REPO="" ENVS='{}'

usage() {
  cat <<'USAGE'
사용법: setup-cloudflare-pages.sh --name 이름 --domain 주소 --build "명령" --output 폴더 [옵션]
  --name    Pages 프로젝트 이름
  --domain  연결할 주소 (예: design.hwang.uno)
  --build   빌드 명령
  --output  빌드 결과 폴더
  --root    빌드를 실행할 폴더 (기본값: 저장소 루트)
  --env     KEY=VALUE 빌드 환경 변수, 여러 번 가능. 비밀값은 넣지 않는다
  --repo    owner/name (기본값: 현재 폴더의 저장소)
토큰: CLOUDFLARE_API_TOKEN 환경 변수 또는 ~/.config/cloudflare/pages-token
USAGE
}
die() { echo "오류: $*" >&2; exit 1; }

while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    --name|--domain|--build|--output|--root|--env|--repo) [[ $# -ge 2 ]] || die "$1 값이 없습니다." ;;
    *) usage >&2; die "알 수 없는 인자: $1" ;;
  esac
  case "$1" in
    --name) NAME="$2" ;;
    --domain) DOMAIN="$2" ;;
    --build) BUILD="$2" ;;
    --output) OUTPUT="$2" ;;
    --root) ROOT="$2" ;;
    --repo) REPO="$2" ;;
    --env) [[ "$2" == ?*=* ]] || die "--env는 KEY=VALUE로 적습니다."
      ENVS=$(jq -c --arg k "${2%%=*}" --arg v "${2#*=}" '.[$k] = {type: "plain_text", value: $v}' <<<"$ENVS") ;;
  esac
  shift 2
done
[[ -n "$NAME" && -n "$DOMAIN" && -n "$BUILD" && -n "$OUTPUT" ]] || { usage >&2; exit 1; }
[[ -n "$REPO" ]] || REPO=$(gh repo view --json nameWithOwner -q .nameWithOwner) || die "저장소를 찾지 못했습니다. --repo로 지정하세요."

TOKEN="${CLOUDFLARE_API_TOKEN:-}"
[[ -n "$TOKEN" || ! -f "$TOKEN_FILE" ]] || TOKEN=$(<"$TOKEN_FILE")
[[ -n "$TOKEN" ]] || die "토큰이 없습니다: $TOKEN_FILE"

# api METHOD 경로 [curl 인자]. 응답은 BODY, 상태는 STATUS. 토큰은 프로세스 목록에 보이지 않게 표준 입력으로 넘긴다
api() {
  local method="$1" path="$2" out; shift 2
  out=$(printf 'header = "Authorization: Bearer %s"\n' "$TOKEN" |
    curl -sS --max-time 60 -K - -X "$method" -w $'\n%{http_code}' "$API$path" "$@") || die "Cloudflare에 연결하지 못했습니다."
  STATUS="${out##*$'\n'}" BODY="${out%$'\n'*}"
}
ok() { [[ "$STATUS" == 2* ]] || die "$1 (HTTP $STATUS): $(jq -r '[.errors[]?|"\(.code) \(.message)"]|join(", ")' <<<"$BODY" 2>/dev/null)"; }
json() { api "$1" "$2" -H 'Content-Type: application/json' --data "$3"; }

# 도메인을 관리하는 영역(예: hwang.uno)과 계정을 찾는다
ZONE="$DOMAIN" ZONE_ID=""
while [[ "$ZONE" == *.* ]]; do
  api GET "/zones?name=$ZONE"; ok "도메인 조회 실패"
  ZONE_ID=$(jq -r '.result[0].id // empty' <<<"$BODY")
  [[ -z "$ZONE_ID" ]] || break
  ZONE="${ZONE#*.}"
done
[[ -n "$ZONE_ID" ]] || die "$DOMAIN 을 관리하는 Cloudflare 도메인을 찾지 못했습니다. 토큰 권한도 확인하세요."
ACCOUNT=$(jq -r '.result[0].account.id' <<<"$BODY")
PROJECTS="/accounts/$ACCOUNT/pages/projects"

# 바꾸기 전에 충돌부터 확인한다
api GET "$PROJECTS/$NAME"
case "$STATUS" in 200) EXISTS=true ;; 404) EXISTS=false ;; *) ok "프로젝트 조회 실패" ;; esac
if $EXISTS; then
  LINKED=$(jq -r '.result.source.config | "\(.owner)/\(.repo_name)"' <<<"$BODY")
  [[ "$LINKED" == "$REPO" ]] || die "$NAME 프로젝트가 이미 다른 저장소($LINKED)에 연결되어 있습니다."
  TARGET=$(jq -r .result.subdomain <<<"$BODY")
fi
api GET "/zones/$ZONE_ID/dns_records?name=$DOMAIN"; ok "DNS 조회 실패"
RECORD=$(jq -r '[.result[]|select(.type=="A" or .type=="AAAA" or .type=="CNAME")|.content]|join(",")' <<<"$BODY")
[[ -z "$RECORD" || ( "$EXISTS" == true && "$RECORD" == "$TARGET" ) ]] || die "$DOMAIN 이 이미 $RECORD 을(를) 가리킵니다. 확인한 뒤 직접 지우고 다시 실행하세요."

CONFIG=$(jq -cn --arg name "$NAME" --arg build "$BUILD" --arg out "$OUTPUT" --arg root "$ROOT" \
  --arg owner "${REPO%%/*}" --arg repo "${REPO#*/}" --argjson env "$ENVS" '{
  name: $name, production_branch: "main",
  build_config: {build_command: $build, destination_dir: $out, root_dir: $root},
  deployment_configs: {production: {env_vars: $env}},
  source: {type: "github", config: {owner: $owner, repo_name: $repo, production_branch: "main",
    production_deployments_enabled: true, preview_deployment_setting: "none", pr_comments_enabled: false}}}')
if $EXISTS; then
  json PATCH "$PROJECTS/$NAME" "$CONFIG"; ok "프로젝트 수정 실패"
  echo "  = 프로젝트 설정 맞춤: $NAME"
else
  json POST "$PROJECTS" "$CONFIG"; ok "프로젝트 생성 실패(Cloudflare 앱이 $REPO 에 접근할 수 있는지 확인)"
  TARGET=$(jq -r .result.subdomain <<<"$BODY")
  echo "  + 프로젝트: $NAME ($TARGET)"
fi

# 도메인을 프로젝트에 먼저 붙인 뒤 DNS를 넣는다. 순서가 바뀌면 522 오류가 난다
api GET "$PROJECTS/$NAME/domains/$DOMAIN"
if [[ "$STATUS" == 404 ]]; then json POST "$PROJECTS/$NAME/domains" "$(jq -cn --arg n "$DOMAIN" '{name: $n}')"; fi
ok "도메인 연결 실패"
if [[ -z "$RECORD" ]]; then
  json POST "/zones/$ZONE_ID/dns_records" "$(jq -cn --arg n "$DOMAIN" --arg c "$TARGET" '{type: "CNAME", name: $n, content: $c, proxied: true}')"
  ok "DNS 등록 실패"
fi
echo "  + 도메인: https://$DOMAIN"

if ! $EXISTS; then
  api POST "$PROJECTS/$NAME/deployments" --form-string branch=main; ok "첫 배포 실패"
  echo "  + 첫 배포 시작"
fi
echo "완료. 몇 분 뒤 https://$DOMAIN 을 확인하세요."
