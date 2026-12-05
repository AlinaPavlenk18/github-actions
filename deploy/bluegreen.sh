#!/usr/bin/env bash
# Blue/green deployment on the prod VM behind NGINX.
set -euo pipefail
cd "$(dirname "$0")"

ACTIVE_CONF=/etc/nginx/gha-ci-lab/active.conf
PUBLIC_URL="${PUBLIC_URL:-https://app.alina-test.pp.ua}"
declare -A PORT=([blue]=3001 [green]=3002 [legacy]=3000)

active_color() {
  case "$(grep -oE '127\.0\.0\.1:[0-9]+' "$ACTIVE_CONF" | cut -d: -f2)" in
    3001) echo blue ;; 3002) echo green ;; *) echo legacy ;;
  esac
}
idle_color() { [ "$(active_color)" = blue ] && echo green || echo blue; }
compose() { local c=$1; shift; COLOR=$c APP_PORT=${PORT[$c]} docker compose -p "gha-app-$c" "$@"; }
health_of() {
  docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' "gha-ci-lab-app-$1" 2>/dev/null || echo missing
}

wait_ready() {   # gate 1 + 2: Docker HEALTHCHECK healthy and readiness /health/db on the colour's port
  local c=$1 h=unknown
  for _ in $(seq 1 45); do
    h=$(health_of "$c")
    if [ "$h" = healthy ] && curl -fsS -m 3 "http://127.0.0.1:${PORT[$c]}/health/db" >/dev/null 2>&1; then
      echo "[$c] healthy + ready"; return 0
    fi
    sleep 2
  done
  echo "::error::[$c] not ready after 90s (health=$h)"
  docker logs --tail 30 "gha-ci-lab-app-$c" 2>&1 || true
  return 1
}

smoke() {        # main endpoint returns 200 with the service JSON and DB readiness is OK; prints the version
  local base=$1 body
  body=$(curl -fsS -m 5 "$base/") || return 1
  grep -q '"service":"gha-ci-lab"' <<<"$body" || return 1
  curl -fsS -m 5 "$base/health/db" >/dev/null || return 1
  sed -n 's/.*"version":"\([^"]*\)".*/\1/p' <<<"$body"
}

switch_to() {    # graceful: NGINX finishes in-flight requests on old workers
  printf 'server 127.0.0.1:%s;\n' "${PORT[$1]}" > "$ACTIVE_CONF"
  sudo -n /usr/sbin/nginx -t -q
  sudo -n /usr/bin/systemctl reload nginx
  echo "NGINX -> $1 (127.0.0.1:${PORT[$1]})"
}

deploy() {
  local tag=$1 cur new ver pub=""
  cur=$(active_color); new=$(idle_color)
  echo "active=$cur  candidate=$new  image_tag=$tag"

  IMAGE_TAG=$tag compose "$new" pull
  IMAGE_TAG=$tag compose "$new" up -d --force-recreate

  if ! wait_ready "$new"; then
    compose "$new" down; echo "::error::deploy blocked before traffic switch; $cur keeps serving"; exit 1
  fi
  if ! ver=$(smoke "http://127.0.0.1:${PORT[$new]}"); then  # gate 3
    echo "::error::candidate smoke test failed; deploy blocked, $cur keeps serving"
    docker logs --tail 30 "gha-ci-lab-app-$new" 2>&1 || true
    compose "$new" down; exit 1
  fi
  echo "[$new] candidate smoke OK, version=$ver"

  switch_to "$new"
  sleep 1
  if pub=$(smoke "$PUBLIC_URL") && [ "$pub" = "$ver" ]; then # gate 4
    echo "public smoke OK: $PUBLIC_URL serves $pub"
  else
    echo "::error::public smoke failed (got '${pub:-none}'); rolling back to $cur"
    switch_to "$cur"; exit 1
  fi

  if [ "$cur" = legacy ]; then docker rm -f gha-ci-lab-app >/dev/null 2>&1 || true; echo "removed legacy container"; fi
  echo "done: $new serves $tag; $cur kept running for instant rollback"
}

rollback() {
  local cur prev v
  cur=$(active_color)
  case "$cur" in blue) prev=green ;; green) prev=blue ;; *) echo "::error::no previous colour"; exit 1 ;; esac
  wait_ready "$prev" || { echo "::error::[$prev] is not running; roll back by tag (Deploy Production with the previous tag)"; exit 1; }
  switch_to "$prev"
  v=$(smoke "$PUBLIC_URL") || { echo "::error::public smoke failed after rollback; switching back"; switch_to "$cur"; exit 1; }
  echo "rolled back: $cur -> $prev, now serving $v"
}

status() {
  echo "active: $(active_color)"
  for c in blue green; do
    printf '%-6s port=%s health=%-9s image=%s\n' "$c" "${PORT[$c]}" "$(health_of "$c")" \
      "$(docker inspect -f '{{.Config.Image}}' "gha-ci-lab-app-$c" 2>/dev/null || echo -)"
  done
}

case "${1:-}" in
  deploy)   deploy "${2:?image tag required}" ;;
  rollback) rollback ;;
  status)   status ;;
  *) echo "usage: $0 deploy <tag> | rollback | status"; exit 2 ;;
esac