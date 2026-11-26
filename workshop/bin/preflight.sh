#!/usr/bin/env bash
# Checks the laptop before anything is downloaded or started: is the container engine usable,
# is there enough memory, are the ports free? `make prep`, `make up` and `make doctor` run it.
# Needs only bash and Docker (or Podman). Skip it with SKIP_PREFLIGHT=1 if it gets in your way.
# Exit codes: 0 = fine, 1 = something to fix, 2 = no usable container engine.
[ "${SKIP_PREFLIGHT:-}" = "1" ] && exit 0
cd "$(dirname "$0")/.." || exit 1
[ -f .env ] && set -a && . ./.env && set +a
# Same choice as the Makefile: Docker if it's installed, otherwise Podman, unless CONTAINER_ENGINE is set.
if [ -z "${CONTAINER_ENGINE:-}" ]; then
  if command -v docker >/dev/null 2>&1; then CONTAINER_ENGINE=docker; else CONTAINER_ENGINE=podman; fi
fi
COMPOSE="$CONTAINER_ENGINE compose"
export PODMAN_COMPOSE_WARNING_LOGS=${PODMAN_COMPOSE_WARNING_LOGS:-false}
fails=0

ok()   { printf '  \033[32m✔\033[0m %s\n' "$1"; }
bad()  { printf '  \033[31m✘\033[0m %s\n      → %s\n' "$1" "$2"; fails=$((fails + 1)); }
warn() { printf '  \033[33m!\033[0m %s\n      → %s\n' "$1" "$2"; }

echo "Laptop"

# --- Container engine -------------------------------------------------------
# `ps`, not `info`: a Docker Desktop that wants you to sign in still answers `info`.
if ! command -v "$CONTAINER_ENGINE" >/dev/null 2>&1; then
  bad "No container engine found ($CONTAINER_ENGINE is not installed)" "install Docker Desktop or Podman: see \"Before the workshop\" in README.md"
  exit 2
fi
if ! err=$("$CONTAINER_ENGINE" ps -q 2>&1 >/dev/null); then
  fix="start Docker Desktop and wait for it to finish starting. If it asks you to sign in, sign in"
  if [ "$CONTAINER_ENGINE" = "podman" ]; then
    fix="start it: podman machine start (on Linux: systemctl --user start podman.socket)"
  elif command -v podman >/dev/null 2>&1 && podman ps -q >/dev/null 2>&1; then
    fix="$fix. Or use Podman, which is working on this laptop: uncomment CONTAINER_ENGINE=podman at the top of .env"
  fi
  bad "$CONTAINER_ENGINE is installed but isn't answering: $(printf '%s' "$err" | tail -1)" "$fix"
  exit 2
fi
ok "$CONTAINER_ENGINE is running"

# --- Compose ----------------------------------------------------------------
# The Makefile uses `up --wait-timeout`, `pull --ignore-buildable` and `compose wait`: Compose 2.20 or later.
if version=$($COMPOSE version --short 2>/dev/null) && [ -n "$version" ]; then
  version=${version#v}
  major=${version%%.*}; rest=${version#*.}; minor=${rest%%.*}
  if [ "$major" -gt 2 ] 2>/dev/null || { [ "$major" -eq 2 ] 2>/dev/null && [ "$minor" -ge 20 ] 2>/dev/null; }; then
    ok "Compose $version"
  else
    warn "Compose $version is older than 2.20: make up may fail" "update Docker Desktop, or the docker-compose-plugin package on Linux"
  fi
else
  fix="install the Compose plugin: https://docs.docker.com/compose/install/"
  [ "$CONTAINER_ENGINE" = "podman" ] && fix="install Docker Compose for Podman to use: brew install docker-compose (or your Linux package manager)"
  bad "\"$COMPOSE\" doesn't work" "$fix"
fi

# --- Memory -----------------------------------------------------------------
# What the engine can use: the Docker Desktop / Colima / Podman machine VM on a Mac or Windows, all of it on Linux.
if [ "$CONTAINER_ENGINE" = "podman" ]; then
  mem=$(podman info --format '{{.Host.MemTotal}}' 2>/dev/null)
  more="podman machine stop; podman machine set --memory 8192; podman machine start"
else
  mem=$(docker info --format '{{.MemTotal}}' 2>/dev/null)
  more="Docker Desktop: Settings > Resources > Memory. Colima: colima stop; colima start --memory 8 --cpu 4. Rancher Desktop: Preferences > Virtual Machine"
fi
case "$mem" in
  ''|*[!0-9]*) warn "Couldn't tell how much memory containers can use" "the workshop needs 6 GB" ;;
  *)
    mb=$((mem / 1048576))
    gb="$((mb / 1024)).$(((mb % 1024) * 10 / 1024)) GB"
    if [ "$mb" -lt 3000 ]; then
      bad "Containers can use only $gb of memory: the stack won't start" "give them 6 GB or more. $more"
    elif [ "$mb" -lt 5500 ]; then
      warn "Containers can use $gb of memory: it may be slow" "6 GB or more is better. $more. Close other containers and heavy apps"
    else
      ok "Memory for containers: $gb"
    fi ;;
esac

# --- Ports ------------------------------------------------------------------
# Only before the stack is up: afterwards it's our own containers holding them.
if [ -n "$($COMPOSE ps -q 2>/dev/null)" ]; then
  ok "The workshop stack is already running (port check skipped)"
else
  busy=0
  port_free() { # variable name, port, what uses it
    if (exec 3<>"/dev/tcp/127.0.0.1/$2") 2>/dev/null; then
      bad "Port $2 is already in use ($3 needs it)" "stop whatever is using it, or pick another port: set $1=$(($2 + 1)) in .env"
      busy=1
    fi
  }
  port_free APP_PORT "${APP_PORT:-3000}" "the travel planner"
  port_free KIBANA_PORT "${KIBANA_PORT:-5601}" "Kibana"
  port_free ES_PORT "${ES_PORT:-9200}" "Elasticsearch"
  port_free PROMETHEUS_PORT "${PROMETHEUS_PORT:-9090}" "Prometheus"
  port_free COLLECTOR_HEALTH_PORT "${COLLECTOR_HEALTH_PORT:-13133}" "the collector's health check"
  [ "$busy" -eq 0 ] && ok "Ports ${APP_PORT:-3000}, ${KIBANA_PORT:-5601}, ${ES_PORT:-9200}, ${PROMETHEUS_PORT:-9090} and ${COLLECTOR_HEALTH_PORT:-13133} are free"
fi

if [ "$fails" -gt 0 ]; then
  # make doctor prints its own summary.
  [ "${1:-}" = "--no-summary" ] || printf '\n%s\n' "$fails problem(s) to fix first. Then run the same command again."
  exit 1
fi
