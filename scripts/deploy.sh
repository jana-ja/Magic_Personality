#!/usr/bin/env bash
# Deployment auf dem Server (D-84, docs/DEPLOYMENT.md, Abschnitt
# "Folge-Deployments"): stellt Magic Personality auf einen bestimmten
# Commit von main um. Ein Rollback ist derselbe Aufruf mit einem älteren
# Commit.
#
#   sudo ./scripts/deploy.sh <commit>
#
# Kommt eine neue Fragebogen-Version dazu (seeds/questionnaire_v<n>.json),
# unten in prepare_database eine seed_questionnaire-Zeile ergänzen.
set -euo pipefail

COMPOSE=(docker compose -f compose.yaml -f compose.prod.yaml)
IMAGE=ghcr.io/jana-ja/magic_personality

fail() { echo "Fehler: $*" >&2; exit 1; }

current_tag() { sed -n 's/^IMAGE_TAG=//p' .env; }

# Ersetzt nur die IMAGE_TAG-Zeile. Die neue Datei ist vollständig, bevor
# sie die alte ablöst, und dank umask nur für root lesbar (Passwörter!).
set_tag() {
  (umask 077 && sed "s/^IMAGE_TAG=.*/IMAGE_TAG=$1/" .env >.env.new) && mv .env.new .env
}

# Die öffentliche Adresse steht bewusst nicht im Repository: erster
# Eintrag aus ALLOWED_HOSTS, der nicht der lokale Healthcheck ist.
health_url() {
  local host
  host=$(sed -n 's/^ALLOWED_HOSTS=//p' .env | tr -d "\"' " | tr ',' '\n' |
    grep -v -x -e localhost -e 127.0.0.1 -e '' | head -n 1) || true
  [ -n "$host" ] || return 1
  echo "https://$host/healthz"
}

# Ein Verwaltungsbefehl im Image der neuen Version. Der laufende
# web-Container und die .env bleiben dabei unverändert.
manage() { IMAGE_TAG=$tag "${COMPOSE[@]}" run --rm --no-deps -T web python manage.py "$@"; }

# Vor dem Umschalten (D-29). Ohne neue Migrationen oder Seeds ändert
# keiner dieser Befehle etwas. "&&" statt "set -e": Das gilt nicht in
# Funktionen, die in einer Bedingung aufgerufen werden.
prepare_database() {
  manage migrate &&
    manage seed_content --locale en &&
    manage seed_questionnaire --questionnaire-version 1 --locale en &&
    manage seed_questionnaire --questionnaire-version 2 --locale en
}

# Startet die Version aus der .env, wartet auf die Healthchecks und fragt
# dann von außen über den Edge-Proxy, so wie ein Browser.
start() {
  "${COMPOSE[@]}" up -d --wait --wait-timeout 120 &&
    curl --fail --silent --show-error --output /dev/null --max-time 10 \
      --retry 5 --retry-delay 2 --retry-all-errors "$url"
}

# Der Speicherplatz ist knapp: nur die laufende und die vorherige Version
# behalten. Betrifft nur sha-Tags, von Hand vergebene Tags bleiben.
remove_old_images() {
  docker image ls --format '{{.Repository}}:{{.Tag}}' "$IMAGE" |
    grep "^$IMAGE:sha-" |
    grep -v -x -F -e "$IMAGE:$1" -e "$IMAGE:$2" |
    xargs -r docker image rm || true
}

main() {
  local commit tag previous previous_commit url rollback=false

  [[ ${1:-} =~ ^[0-9a-f]{7,40}$ ]] ||
    fail "Aufruf: deploy.sh <commit>, zum Beispiel deploy.sh af08c7b"
  cd "$(dirname "$0")/.." # Verzeichnis mit compose.yaml/compose.prod.yaml
  # Eine Shell-Variable hätte Vorrang vor der .env.
  unset IMAGE_TAG
  [ -w .env ] || fail "kein Zugriff auf .env, bitte mit sudo aufrufen"
  previous=$(current_tag)
  [ -n "$previous" ] || fail "IMAGE_TAG fehlt in der .env (docs/DEPLOYMENT.md)"
  url=${HEALTH_URL:-$(health_url)} || fail "keine Domain in ALLOWED_HOSTS gefunden"

  # CI veröffentlicht Images nur für main, unter dem vollen Commit-Hash.
  git fetch --quiet origin main
  commit=$(git rev-parse --verify --quiet "$1^{commit}") || fail "Commit $1 nicht gefunden"
  git merge-base --is-ancestor "$commit" origin/main || fail "Commit $1 ist nicht auf main"
  tag=sha-$commit
  if [ "$tag" != "$previous" ] &&
    git merge-base --is-ancestor "$commit" "${previous#sha-}" 2>/dev/null; then
    rollback=true
  fi

  # Erst laden, dann ändern: Schlägt das fehl, läuft alles weiter wie bisher.
  # Nur "web", damit nicht nebenbei ein neues Postgres-Image die Datenbank neu
  # startet. Ein Commit-Tag ändert sich nie, ein vorhandenes Image reicht also.
  echo "Neue Version: $tag (bisher: $previous)"
  docker image inspect "$IMAGE:$tag" >/dev/null 2>&1 ||
    IMAGE_TAG=$tag "${COMPOSE[@]}" pull --quiet web ||
    fail "Image nicht ladbar. Ist die CI für diesen Commit fertig und grün?"

  # Compose-Dateien und Skripte kommen aus dem Repository, nicht aus dem Image.
  previous_commit=$(git rev-parse HEAD)
  git merge --ff-only --quiet origin/main

  # Ein Rollback lässt die Datenbank in Ruhe: Älteren Images können neuere
  # Seed-Dateien fehlen, und Migrationen rückwärts könnten Daten löschen.
  if [ "$rollback" = true ]; then
    echo "Älterer Commit: Migrationen und Seeds werden übersprungen"
  elif ! prepare_database; then
    git reset --quiet --keep "$previous_commit"
    fail "Migration oder Seed fehlgeschlagen, $previous läuft unverändert weiter"
  fi

  set_tag "$tag"
  if start; then
    "${COMPOSE[@]}" ps
    echo "Fertig: $tag läuft. Zurück mit: sudo $PWD/scripts/deploy.sh ${previous#sha-}"
    [ "$tag" = "$previous" ] || remove_old_images "$tag" "$previous"
    return
  fi

  "${COMPOSE[@]}" logs --tail 30 web >&2 || true
  [ "$tag" != "$previous" ] || fail "$tag wird nicht gesund, und es gibt keine andere Version zum Zurückgehen"
  echo "$tag wird nicht gesund, zurück zu $previous" >&2
  git reset --quiet --keep "$previous_commit" # auch die Konfiguration kann schuld sein
  set_tag "$previous"
  start || fail "auch $previous startet nicht, bitte prüfen: sudo ${COMPOSE[*]} ps"
  fail "$tag wurde nicht übernommen, $previous läuft wieder"
}

# Bash liest Skripte stückweise, und "git merge" kann diese Datei im Lauf
# austauschen. In einer Funktion ist alles vorher gelesen, "exit" beendet
# das Lesen danach.
main "$@"
exit
