# Deployment

Task 1.12 (`docs/ROADMAP.md`), ARCHITECTURE.md §11. Bringt v0.1 auf den kleinen eigenen Server (NFR-10). Ziel dieser Datei: einmal von Grund auf durchgespielt, nicht nur am Schreibtisch entworfen — der genaue Wortlaut der Befehle ist mit `docker compose -f compose.yaml -f compose.prod.yaml` lokal geprüft (D-50/D-52 in `docs/DECISIONS.md`), das echte Zusammenspiel mit DNS, Firewall und Let's-Encrypt-ACME lässt sich nur auf dem echten Server verifizieren.

## Voraussetzungen

- Docker und Docker Compose v2 (`docker compose version`, nicht das alte `docker-compose`) auf dem Server.
- Der gemeinsame **Edge-Proxy** des Servers läuft (Repository `jana-ja/Server`, `edge/`, D-83): Er hält die Ports 80/443, holt die Zertifikate und leitet die Domain an `magic-web:8000` weiter. Das Docker-Netz `edge` existiert (`docker network create edge`). Domain, DNS und Let's-Encrypt-Kontaktadresse werden dort konfiguriert, nicht hier.
- Das GHCR-Image `ghcr.io/jana-ja/magic_personality` ist aktuell **privat** (per `docker pull` ohne Login geprüft: `unauthorized`) — auf dem Server vor dem ersten `pull` einmalig `docker login ghcr.io` mit einem Personal Access Token (Scope `read:packages`) ausführen. Wer stattdessen lieber ohne Token auskommen möchte, kann das Package auf GitHub unter Package-Einstellungen auf öffentlich stellen (unproblematisch, solange kein Quellcode oder Secret im Image landet — beides ist hier nicht der Fall, `.env` wird zur Laufzeit gemountet, nicht eingebacken).

## Einmalige Einrichtung

1. Verzeichnis auf dem Server anlegen, z. B. `/opt/magic_personality`.
2. Genau vier Dateien aus dem Repository dorthin bringen — kein vollständiger Checkout nötig, das *Image* kommt fertig gebaut aus der Registry, ein `Dockerfile` oder Quellcode braucht der Server nie:
   - `compose.yaml`
   - `compose.prod.yaml`
   - `scripts/backup.sh` (Task 2.14, siehe "Backups" unten)
   - `scripts/deploy.sh` (siehe "Folge-Deployments" unten)

   **Nicht** `compose.override.yaml` — die ist nur für lokale Entwicklung gedacht (D-50) und würde Host-Ports öffnen, die in Produktion bewusst geschlossen bleiben.

   Empfohlener Weg, weil diese Dateien sich künftig auch mal ändern (neuer Healthcheck, andere Caddy-Direktive, …) und dann erneut auf den Server müssen: ein **Sparse Checkout** statt Einzeldateien per Hand zu kopieren — danach reicht `git pull`, um sie zu aktualisieren, ohne den Rest des Repos (App-Code, Tests, `docs/`) mitzuschleppen. `git sparse-checkout set` erwartet im Standard-Modus ("Cone Mode") **Verzeichnisse**, keine einzelnen Dateien — die beiden Root-Dateien liegen aber im Repository-Wurzelverzeichnis. `--no-cone` schaltet auf den älteren, musterbasierten Modus um, der einzelne Pfade akzeptiert (führendes `/` verankert den Pfad an der Repo-Wurzel, sonst würde z. B. `compose.yaml` auch gleichnamige Dateien in Unterordnern mitnehmen):

   ```bash
   git clone --filter=blob:none --sparse https://github.com/jana-ja/Magic_Personality.git .
   git sparse-checkout set --no-cone /compose.yaml /compose.prod.yaml /scripts/backup.sh /scripts/deploy.sh
   ```

   Alternative ohne Git, für einzelne, seltene Aktualisierungen: die Rohdatei direkt von GitHub laden (`https://raw.githubusercontent.com/jana-ja/Magic_Personality/main/<datei>`), z. B. `curl -O https://raw.githubusercontent.com/jana-ja/Magic_Personality/main/compose.prod.yaml`.
3. `.env` im selben Verzeichnis anlegen (niemals ins Repository commiten):

   ```bash
   # Zufälligen SECRET_KEY erzeugen:
   python3 -c "import secrets; print(secrets.token_urlsafe(50))"
   ```

   ```env
   SECRET_KEY=<generierter Wert>
   ALLOWED_HOSTS=<domain>,localhost
   INVITE_CODE=<frei gewählt, mit dem kleinen Nutzerkreis geteilt>

   POSTGRES_USER=magic_personality
   POSTGRES_PASSWORD=<eigenes, langes Passwort>
   POSTGRES_DB=magic_personality

   IMAGE_TAG=sha-<voller Commit-Hash>
   ```

   `IMAGE_TAG` legt fest, welche Version läuft (D-84): `sha-` und der volle, 40-stellige Hash eines Commits auf `main`, für den die CI durchgelaufen ist. Den neuesten zeigt `git rev-parse origin/main`. Der Eintrag ist Pflicht: Fehlt er, bricht jeder Compose-Befehl mit `compose.prod.yaml` ab, auch das nächtliche Backup. Später ändert ihn `scripts/deploy.sh`.

   `DATABASE_URL` und `SECURE_SSL_REDIRECT` müssen hier **nicht** stehen — `compose.yaml` setzt `DATABASE_URL` selbst auf den internen Compose-Hostnamen `db`, und `SECURE_SSL_REDIRECT` hat in `config/settings/prod.py` bereits den passenden Default `True` (D-52).

   `localhost` gehört in `ALLOWED_HOSTS`, weil der Healthcheck aus `compose.yaml` innerhalb des Containers `http://localhost:8000/healthz` aufruft. Fehlt der Eintrag, antwortet Django mit 400 und `web` bleibt dauerhaft `unhealthy`, obwohl die Seite von außen funktioniert. Von außen ist `localhost` nicht nutzbar, weil der Edge-Caddy nur Anfragen für die Domain weiterleitet.

## Erstes Deployment

Alle Befehle im Verzeichnis aus dem vorigen Schritt, mit beiden Compose-Dateien:

```bash
docker compose -f compose.yaml -f compose.prod.yaml pull
docker compose -f compose.yaml -f compose.prod.yaml run --rm web python manage.py migrate
docker compose -f compose.yaml -f compose.prod.yaml run --rm web python manage.py seed_content --locale en
docker compose -f compose.yaml -f compose.prod.yaml run --rm web python manage.py seed_questionnaire --questionnaire-version 1 --locale en
docker compose -f compose.yaml -f compose.prod.yaml run --rm web python manage.py seed_questionnaire --questionnaire-version 2 --locale en
docker compose -f compose.yaml -f compose.prod.yaml up -d
```

Migrations laufen bewusst als **eigener** Schritt vor `up -d`, nicht beim Containerstart (D-29) — sonst migrieren mehrere Worker gleichzeitig, und ein Fehlschlag zeigt sich erst im Log statt im Deployment selbst.

`seed_content` ist ein **eigener** Schritt, keine Migration (ARCHITECTURE.md §9/§1.1): Die Migrationen legen nur die leeren Strukturzeilen an (fünf Farben, 31 Kombinationen — "bewusst noch ohne Inhalt", `apps/colors/migrations/0002_seed_colors_and_combinations.py`), Namen, Ziel/Mittel, Eigenschaften, Perspektiven und Themes kommen erst mit diesem Befehl aus `seeds/colors_en.json`. Ohne ihn läuft die Seite scheinbar normal (Fünfeck mit den fünf Farbnamen, Struktur, Navigation — die kommen aus den Migrationen), zeigt aber zu jeder Auswahl nur leere Inhalte. Idempotent (D-Entscheidung, ARCHITECTURE.md §9), also gefahrlos bei jedem Deployment erneut ausführbar.

`seed_questionnaire` ist aus demselben Grund ein eigener Schritt (ARCHITECTURE.md §9): Die Fragen kommen ausschließlich aus `seeds/questionnaire_v<version>.json`. Ohne ihn liefert `/quiz/` 404 ("No published questionnaire available yet."), weil der Test nur veröffentlichte Versionen anbietet. Für eine veröffentlichte, unveränderte Version ändert ein erneuter Lauf nichts (FR-T6, `seeds/questionnaire_README.md`). Jede Version hat eine eigene Zeile; alte Versionen bleiben stehen, damit ihre Ergebnisse auswertbar bleiben. `/quiz/` zeigt immer die neueste veröffentlichte Version — eine unveröffentlichte v2 wird eingespielt, aber noch nicht angeboten.

Danach prüfen:

```bash
docker compose -f compose.yaml -f compose.prod.yaml ps          # alle drei "healthy"/"running"
cd /opt/server/edge && docker compose logs caddy && cd -       # Edge-Caddy: Zertifikat ausgestellt? Fehler beim ACME-Challenge?
curl -i https://<domain>/healthz                                 # 200, ohne Zugangssperre erreichbar (nur GET: "curl -I" sendet HEAD und bekommt 405)
curl -I https://<domain>/                                        # 302 auf /gate/ — alles andere ist gesperrt
```

`web` und `db` veröffentlichen in Produktion bewusst keinen Host-Port (D-50) — sie sind ausschließlich über den Edge-Caddy erreichbar, nicht direkt per `<server-ip>:8000` oder `:5432`.

## Folge-Deployments

Ein Befehl mit dem Commit, der laufen soll (mindestens 7 Zeichen des Hashes):

```bash
sudo ./scripts/deploy.sh <commit>
```

Der Commit muss auf `main` liegen, und seine CI muss durchgelaufen sein, denn erst sie veröffentlicht das Image (D-31/D-76). Bei Änderungen an der Datenbank vorher ein frisches Backup anlegen: `sudo ./scripts/backup.sh`.

Was das Skript tut (D-84):

1. Commit prüfen und das Image für `web` holen. Klappt das nicht, bricht es ab, und die alte Version läuft unverändert weiter. Das Postgres-Image holt es bewusst nicht, sonst könnte ein Deployment nebenbei die Datenbank neu starten.
2. Compose-Dateien und Skripte per Git auf den Stand von `main` bringen. Ein eigenes `git pull` ist nicht nötig.
3. `migrate`, `seed_content` und `seed_questionnaire` mit dem neuen Image ausführen, während die alte Version weiterläuft (D-29). Ohne neue Migrationen oder Seeds ändert das nichts. Schlägt ein Schritt fehl, bleibt die alte Version aktiv.
4. `IMAGE_TAG` in der `.env` ändern, neu starten und warten, bis alles `healthy` ist.
5. Von außen `https://<domain>/healthz` abfragen. Die Domain ist der erste Eintrag in `ALLOWED_HOSTS`, der nicht `localhost` ist.
6. Wird die neue Version nicht gesund: Logs zeigen und die vorherige Version zurückholen.
7. Sonst ältere `sha-`Images löschen, bis auf die laufende und die vorherige Version.

Beim Umschalten ist die Seite einige Sekunden nicht erreichbar. Kommt eine neue Fragebogen-Version dazu, im Skript eine `seed_questionnaire`-Zeile ergänzen.

**Welche Version läuft?**

```bash
sudo docker inspect --format '{{.Config.Image}}' magic-web-1
```

### Rollback

Derselbe Befehl mit einem älteren Commit. Das Skript nennt den passenden nach jedem Deployment.

Zurück geht nur das Image. Bei einem Commit, der älter als der laufende ist, überspringt das Skript Migrationen und Seeds; die Compose-Dateien bleiben auf dem Stand von `main`, und die Datenbank behält das neue Schema. Eine Migration darf deshalb nichts entfernen oder umbenennen, was die vorherige Version noch benutzt.

### Einmalige Umstellung von `latest`

Nur für einen Server, dessen `.env` noch kein `IMAGE_TAG` hat. Die Reihenfolge ist wichtig: Kommt die neue `compose.prod.yaml` zuerst, schlägt bis zum Eintrag auch das nächtliche Backup fehl.

1. Den Commit des laufenden Images als `IMAGE_TAG` eintragen:

   ```bash
   sudo docker inspect --format '{{index .Config.Labels "org.opencontainers.image.revision"}}' magic-web-1
   printf '\nIMAGE_TAG=sha-<voller Commit-Hash>\n' | sudo tee -a .env >/dev/null
   sudo grep '^IMAGE_TAG=' .env          # genau eine Zeile
   ```

2. Erst danach das neue Skript holen und damit deployen:

   ```bash
   sudo git pull --ff-only
   sudo ./scripts/deploy.sh <commit>
   ```

## Umstieg auf PostgreSQL 18 (einmalig, D-85)

PostgreSQL 18 kann die Datendateien von 16 nicht lesen. Die Daten ziehen deshalb per Dump in ein neues Volume (`postgres_data_18`) um. Das alte Volume (`postgres_data`) bleibt unverändert und ist der Rückweg. Die Seite ist dabei einige Minuten nicht erreichbar.

**Nicht über `scripts/deploy.sh`:** Es zieht keine Daten um. Es würde mit leerer Datenbank starten, am Healthcheck scheitern und zur alten Version samt alter Datenbank zurückkehren. Bis der Umzug erledigt ist, also kein anderes Deployment.

Alle Befehle im Projektverzeichnis auf dem Server. Jeden Schritt erst prüfen, dann weitergehen.

1. **Vorbereiten, die Seite läuft noch.** Den aktuellen Commit für den Rückweg notieren, Speicherplatz ansehen und das Image bereitstellen, falls es fehlt:

   ```bash
   sudo git rev-parse --short HEAD
   df -h /
   sudo docker image inspect --format '{{.Id}}' postgres:18.7 || sudo docker pull postgres:18.7
   ```

2. **`web` stoppen**, damit nach dem Dump nichts mehr geschrieben wird:

   ```bash
   sudo docker compose -f compose.yaml -f compose.prod.yaml stop web
   ```

3. **Backup anlegen, prüfen und außerhalb von Docker ablegen.** Die Kopie enthält Nutzerdaten, später löschen:

   ```bash
   sudo ./scripts/backup.sh
   sudo sh -c 'umask 077; docker exec magic-db-1 sh -c "cat \$(ls -t /backups/*.sql.gz | head -1)" > /root/magic-pg16.sql.gz'
   sudo sh -c 'gzip -t /root/magic-pg16.sql.gz && gunzip -c /root/magic-pg16.sql.gz | grep "database dump complete"'
   ```

4. **Prüfsumme über alle Daten notieren** (Prüfsumme und Anzahl Bytes). Die Warnung zu `posts_comment` ist harmlos, dieser Dump wird nicht eingespielt:

   ```bash
   sudo docker exec magic-db-1 bash -c 'set -o pipefail; pg_dump --data-only --disable-triggers -U "$POSTGRES_USER" "$POSTGRES_DB" | grep -v -E "^(--|SET |SELECT pg_catalog.set_config|.(un)?restrict |$)" | LC_ALL=C sort | cksum'
   ```

5. **Neue Compose-Dateien holen und die leere Datenbank starten:**

   ```bash
   sudo git pull --ff-only
   sudo docker compose -f compose.yaml -f compose.prod.yaml up -d --no-deps --wait db
   sudo docker exec magic-db-1 postgres --version
   ```

   Hier muss 18.7 stehen. Bei 16 nicht weitermachen: Die Prüfsummen wären sonst auch ohne Umzug gleich.

6. **Dump einspielen.** Ein Fehler bricht ab und lässt die neue Datenbank leer:

   ```bash
   sudo docker exec magic-db-1 bash -c 'set -o pipefail; f=$(ls -t /backups/*.sql.gz | head -1); echo "$f"; gunzip -c "$f" | psql -q -U "$POSTGRES_USER" -d "$POSTGRES_DB" --single-transaction -v ON_ERROR_STOP=1 >/dev/null && echo "Restore ok"'
   sudo docker exec magic-db-1 sh -c 'vacuumdb --analyze-only -q -U "$POSTGRES_USER" "$POSTGRES_DB"'
   ```

   Danach den Befehl aus Schritt 4 wiederholen. Beide Zahlen müssen übereinstimmen.

7. **`web` starten und prüfen**, auch die Anmeldung im Browser:

   ```bash
   sudo docker compose -f compose.yaml -f compose.prod.yaml up -d --no-deps --pull never --wait web
   curl -i https://<domain>/healthz
   ```

8. **Ein Backup aus PostgreSQL 18 anlegen** und gegen eine Wegwerf-Datenbank einspielen (Abschnitt „Wiederherstellung", Schritt 2).

**Rückweg:** Nur sinnvoll, solange auf der neuen Datenbank noch nichts Wichtiges geschrieben wurde, denn das alte Volume kennt den Stand vom Umzug. `<alter-commit>` ist der aus Schritt 1:

```bash
sudo docker compose -f compose.yaml -f compose.prod.yaml stop web
sudo git reset --keep <alter-commit>
sudo docker compose -f compose.yaml -f compose.prod.yaml up -d --no-deps --pull never --wait db
sudo docker compose -f compose.yaml -f compose.prod.yaml up -d --no-deps --pull never --wait web
```

Vor einem zweiten Versuch das neue Volume löschen: `sudo docker volume rm magic_postgres_data_18`.

**Aufräumen, erst nach einigen Tagen** und nur, wenn `sudo docker inspect --format '{{range .Mounts}}{{println .Name}}{{end}}' magic-db-1` das Volume `magic_postgres_data_18` zeigt:

```bash
sudo docker volume rm magic_postgres_data
sudo docker image rm postgres:16
sudo rm /root/magic-pg16.sql.gz
```

**Lokale Entwicklung:** `docker compose up` startet mit einer leeren Datenbank. Danach `migrate`, `seed_content` und `seed_questionnaire` ausführen. Die bisherigen lokalen Daten bleiben im alten Volume liegen.

**Geprobt** (2026-12-26, lokal mit `compose.yaml`/`compose.prod.yaml`, 16.15 auf 18.7, Seeds und 40 Testkonten): Umzug mit gleichen Prüfsummen, Backup aus 18 in eine Wegwerf-Datenbank, `scripts/deploy.sh` vor und nach dem Umzug und der Rückweg.

## CI/CD — warum kein automatischer Deploy

`.github/workflows/ci.yml` baut und veröffentlicht bei jedem Push auf `main` automatisch ein neues Image (D-31) — das ist **Continuous Delivery**: ein deploybares Artefakt entsteht ohne Zutun. Der letzte Schritt, dieses Artefakt tatsächlich auf dem Server laufen zu lassen (**Continuous Deployment**), bleibt hier bewusst ein manueller Aufruf der Befehle oben, kein Auto-Trigger.

Der Grund ist nicht Bequemlichkeit, sondern D-29: Migrations müssen *vor* dem Neustart von `web` laufen, als eigener, beobachtbarer Schritt. Ein rein image-beobachtender Auto-Updater (das verbreitetste Muster dafür heißt "Watchtower" — ein Container, der neue Digests erkennt und automatisch neu startet) kennt diesen Zwischenschritt nicht: Er würde `web` einfach mit dem neuen Image neu starten, sobald es in der Registry auftaucht — bei einer Migration, die neue Spalten oder Tabellen braucht, liefe die neue Codeversion dann gegen ein noch altes Schema. Für 3–10 Nutzende ist der manuelle Trigger (oder — wie jetzt — ein kleines Deploy-Skript, siehe „Folge-Deployments") kein nennenswerter Mehraufwand — ein "richtiges" CD mit automatischem Trigger würde stattdessen entweder den Migrationsschritt mit eingebaut bekommen (ein Skript, das CI selbst per SSH auf dem Server ausführt) oder bräuchte eine Möglichkeit, "Image da, aber noch nicht anwenden" von "jetzt anwenden" zu trennen — beides zusätzliche Komplexität, die diese Größenordnung (noch) nicht rechtfertigt.

## Nach den ersten Tagen: HSTS anheben

`SECURE_HSTS_SECONDS` steht bewusst konservativ auf einer Stunde (D-52) — ein Fehler im frischen TLS-Aufbau soll sich nicht für ein ganzes Jahr im Browser-Cache festsetzen. Sobald HTTPS ein paar Tage zuverlässig lief:

```env
SECURE_HSTS_SECONDS=31536000
```

in der Server-`.env`, dann `docker compose -f compose.yaml -f compose.prod.yaml up -d web` (nur `web` neu starten, `db` bleibt unberührt).

## Backups (Task 2.14, ARCHITECTURE.md §11.4)

Nächtlicher `pg_dump`, gepackt (`gzip`) und geschrieben in ein eigenes Docker-Volume (`postgres_backups`, `compose.prod.yaml`) — kein eigener vierter Container, `scripts/backup.sh` läuft über den bereits laufenden `db`-Dienst. Aufbewahrung 14 Tage; ältere Dumps entfernt das Skript bei jedem Lauf selbst.

### Einrichten (einmalig)

Cron-Eintrag auf dem Server, z. B. mit `crontab -e`:

```cron
0 3 * * * cd /opt/magic_personality && ./scripts/backup.sh >> backup.log 2>&1
```

Läuft dann jede Nacht um 03:00 Uhr Serverzeit. `backup.log` im selben Verzeichnis hält die Ausgabe fest — bei einem stillen Fehlschlag (Container down, Festplatte voll) ist das die erste Anlaufstelle.

### Wiederherstellung

Bewusst **kein** Skript dafür — eine Wiederherstellung ist ein seltener, folgenreicher Eingriff, der jedes Mal eine bewusste Entscheidung braucht (welches Backup, welche Zieldatenbank), keine automatisierte Routine wie das Backup selbst.

1. Verfügbare Dumps auflisten:
   ```bash
   docker compose -f compose.yaml -f compose.prod.yaml exec db ls -la /backups
   ```
2. **Erst gegen eine Wegwerf-Datenbank prüfen**, nie direkt in die echte einspielen:
   ```bash
   docker compose -f compose.yaml -f compose.prod.yaml exec -T db sh -c \
     'PGPASSWORD="$POSTGRES_PASSWORD" psql -U "$POSTGRES_USER" -d postgres -c "CREATE DATABASE restore_check OWNER \"$POSTGRES_USER\";"'
   docker compose -f compose.yaml -f compose.prod.yaml exec -T db sh -c \
     'gunzip -c /backups/<datei>.sql.gz | PGPASSWORD="$POSTGRES_PASSWORD" psql -U "$POSTGRES_USER" -d restore_check -v ON_ERROR_STOP=1'
   ```
   Stichprobe gegen die Wegwerf-Datenbank (Zeilenzahlen, ob sie plausibel zum erwarteten Zeitpunkt des Dumps passen):
   ```bash
   docker compose -f compose.yaml -f compose.prod.yaml exec -T db sh -c \
     'PGPASSWORD="$POSTGRES_PASSWORD" psql -U "$POSTGRES_USER" -d restore_check -c "select count(*) from accounts_profile;"'
   ```
   Danach aufräumen: `DROP DATABASE restore_check;` (gleicher Verbindungsaufbau wie beim Anlegen, `-d postgres`).
3. **Erst wenn Schritt 2 überzeugt**, die echte Datenbank ersetzen — das braucht `web` gestoppt (offene Verbindungen verhindern sonst `DROP DATABASE`) und ist der eigentliche Ernstfall:
   ```bash
   docker compose -f compose.yaml -f compose.prod.yaml stop web
   docker compose -f compose.yaml -f compose.prod.yaml exec -T db sh -c \
     'PGPASSWORD="$POSTGRES_PASSWORD" psql -U "$POSTGRES_USER" -d postgres -c "DROP DATABASE \"$POSTGRES_DB\";" -c "CREATE DATABASE \"$POSTGRES_DB\" OWNER \"$POSTGRES_USER\";"'
   docker compose -f compose.yaml -f compose.prod.yaml exec -T db sh -c \
     'gunzip -c /backups/<datei>.sql.gz | PGPASSWORD="$POSTGRES_PASSWORD" psql -U "$POSTGRES_USER" -d "$POSTGRES_DB" -v ON_ERROR_STOP=1'
   docker compose -f compose.yaml -f compose.prod.yaml start web
   ```

**Einmal geprobt** (2026-09-17, lokal gegen `compose.yaml`/`compose.prod.yaml` — derselbe Mechanismus, den auch der Server verwendet, nur ohne Caddy/TLS davor): `scripts/backup.sh` gegen die lokale Entwicklungsdatenbank laufen lassen, den entstandenen Dump in eine frisch angelegte `restore_rehearsal`-Datenbank eingespielt (Schritt 2 oben) und die Zeilenzahlen dreier Tabellen (`accounts_profile`, `quiz_testresult`, `colors_colorcombination`) sowie die tatsächlichen Nickname-Werte gegen die Ursprungsdatenbank verglichen — identisch. Die Wegwerf-Datenbank danach gelöscht. Schritt 3 (Ersetzen der echten Datenbank) wurde bewusst **nicht** an einer Datenbank mit echten Nutzerdaten geprobt; der SQL-Inhalt ist zwischen Schritt 2 und 3 identisch, nur das Ziel unterscheidet sich.

**Erneut geprobt** (2026-09-17, Task 3.6/Release-Durchsicht v1.0, derselbe Ablauf, diesmal ausdrücklich gegen den seit M3 gewachsenen Schema-Stand): `db` einmal mit allen drei Compose-Dateien zusammen hochgefahren (`-f compose.yaml -f compose.override.yaml -f compose.prod.yaml up -d db`, damit sowohl der Host-Port aus `compose.override.yaml` als auch das `postgres_backups`-Volume aus `compose.prod.yaml` gleichzeitig da sind — mit nur `-f compose.yaml -f compose.prod.yaml` allein, wie im Server-Befehl oben, verschwindet lokal der Host-Port, weil `compose.override.yaml` dann nicht mehr automatisch eingelesen wird). `scripts/backup.sh` gelaufen, in eine frische `restore_check`-Datenbank eingespielt (Schritt 2), Zeilenzahlen von `accounts_profile`/`quiz_testresult`/`colors_colorcombination` sowie zusätzlich `social_friendship` (Task 3.4, seit dem letzten Probelauf neu) gegen die Ursprungsdatenbank verglichen — identisch, `\d social_friendship` zeigte alle drei Constraints aus `apps.social.models.Friendship.Meta` (D-67) korrekt wiederhergestellt. Wegwerf-Datenbank danach gelöscht.

## Admin-Zugang (D-71)

Das Django-Admin liegt unter `/admin/` (hinter der Zugangssperre, also erst den Invite-Code eingeben). Hinein kommt nur ein Account mit `is_staff`. Einen vorhandenen Account zum Superuser machen — bevorzugt statt `createsuperuser`, weil das einen Account **ohne Profil** anlegt (der Nickname im Kopfbereich bliebe leer, `/accounts/profile/` gäbe 404):

```bash
docker compose -f compose.yaml -f compose.prod.yaml exec web python manage.py shell -c \
  "from apps.accounts.models import User; User.objects.filter(email='deine@mail.example').update(is_staff=True, is_superuser=True)"
```

Danach in `/admin/` mit den normalen Zugangsdaten anmelden. Weitere Admins lassen sich dort selbst über „Users" ernennen.

**Ein drittes Mal geprobt** (2026-09-19, Task 4.10/Release-Durchsicht v1.2, gleicher Ablauf wie zuvor mit allen drei Compose-Dateien): Dump mit `scripts/backup.sh`, Einspielen in eine Wegwerf-Datenbank (Schritt 2), Zeilenzahlen von `accounts_profile`, `accounts_colorassignment`, `quiz_testresult`, `social_friendship` und `colors_colorcombination` gegen die Ursprungsdatenbank verglichen — identisch —, die drei Constraints von `social_friendship` vorhanden und ein Prüfsummen-Vergleich über Nickname und Bio aller Profile identisch. Wegwerf-Datenbank danach gelöscht.

**Ein viertes Mal geprobt** (2026-09-20, Task 5.9/Release-Durchsicht v1.3), diesmal ausdrücklich mit den neuen Tabellen `posts_post` und `posts_report`: `scripts/backup.sh` gegen den laufenden `db`-Container, Einspielen in eine Wegwerf-Datenbank (Schritt 2). Verglichen wurden vorher und nachher Zeilenzahlen (19 Beiträge, 1 Meldung, 4 Profile) samt Inhalts-Prüfsummen über Beiträge, Meldungen, Profile und Testergebnisse sowie alle Constraints und Indizes beider Tabellen (Textlänge, kanonischer Farbcode, nichtleerer Titel, `UNIQUE (reporter, post)`, drei Fremdschlüssel) — 24 Zeilen, identisch. Die Fremdschlüssel stehen in der Datenbank auf `NO ACTION`, das Kaskadieren beim Löschen leistet wie im ganzen Projekt Django; ein direktes `DELETE` per SQL nähme Kinder nicht mit. Wegwerf-Datenbank und Dump danach gelöscht.

**Ein fünftes Mal geprobt** (2026-09-23, Task 6.7/Release-Durchsicht v1.4), diesmal mit den neuen Tabellen `posts_comment` und `posts_postseen`: `scripts/backup.sh` gegen den laufenden `db`-Container, Einspielen in eine Wegwerf-Datenbank (Schritt 2), mit eigens angelegten Testdaten (2 Profile, 1 Beitrag, 3 Kommentare — davon einer eine Antwort und einer eine Hülle —, 1 `PostSeen`-Zeile), damit der Vergleich auch wirklich Inhalt bewegt statt nur Nullen gegen Nullen zu prüfen. Verglichen wurden Zeilenzahlen (4 Profile, 1 Beitrag, 3 Kommentare, 1 `PostSeen`-Zeile), eine Inhalts-Prüfsumme über Nummer, Text und Autor aller Kommentare sowie der Wasserstand (`last_seen_number`) der `PostSeen`-Zeile — identisch. `\d posts_comment`/`\d posts_postseen` zeigten alle Constraints aus `apps.posts.models` korrekt wiederhergestellt: `comment_unique_number_per_post`, `comment_body_max_length`, die drei Fremdschlüssel von `posts_comment` (Autor, Beitrag, `reply_to`) sowie `post_seen_once_per_person_and_post` und die beiden Fremdschlüssel von `posts_postseen`. Testdaten, Wegwerf-Datenbank und Dump danach gelöscht.

**Ein sechstes Mal geprobt** (2026-09-24, Task 7.4/Release-Durchsicht v1.5), diesmal mit der neuen Tabelle `posts_pin`: `scripts/backup.sh` gegen den laufenden `db`-Container, Einspielen in eine Wegwerf-Datenbank (Schritt 2), mit eigens angelegten Testdaten (2 Profile, 1 Beitrag, 1 Kommentar, 2 Pins — einer auf den Beitrag, einer auf den Kommentar). Verglichen wurden Zeilenzahlen (4 Profile, 2 Pins) und eine Inhalts-Prüfsumme über Person und Ziel beider Pins — identisch. `\d posts_pin` zeigte alle Constraints aus `Pin.Meta` korrekt wiederhergestellt: `pin_exactly_one_of_post_or_comment`, die beiden partiellen `UNIQUE`-Indizes (`pin_once_per_person_and_post`/`_and_comment`) und alle drei Fremdschlüssel (Profil, Beitrag, Kommentar). Testdaten, Wegwerf-Datenbank und Dump danach gelöscht.

> Die folgenden Release-Hinweise beschreiben den Stand ihrer Version. `scripts/deploy_full.sh` gibt es seit D-84 nicht mehr, `scripts/deploy.sh` führt Migrationen und Seeds immer mit aus.

## Release-Hinweise v1.5 (Pinnwand)

Wie v1.3/v1.4 braucht v1.5 ein **vollständiges** Deployment:

- **Migrationen:** `posts.0006_pin` — eine neue Tabelle (`Pin`, Task 7.1); `posts_post`, `posts_comment` und `posts_report` selbst unverändert. Deshalb `scripts/deploy_full.sh`, nicht `scripts/deploy.sh`. Seeds ändern sich nicht, keine neue Abhängigkeit und kein neues JavaScript (Pinnen ist derselbe HTMX-Knopf-Baustein wie Melden/Kommentieren).
- **Neue Adressen** (alle hinter Gate und Login): `/posts/<id>/pin/`, `/posts/<id>/comments/<id>/pin/`. Der Standardtab des Profils (`/u/<nickname>/`) zeigt jetzt die Pinnwand statt des „Coming soon"-Platzhalters — dieselbe Adresse wie zuvor, keine neue URL dafür nötig. `compose*.yaml`, `Dockerfile` und `Caddyfile` sind unverändert.
- **Admin:** Pins unter „Pins" (nur lesbar, `ReadOnlyAdmin` wie `PostSeen` — keine Moderation vorgesehen, Pinnen ist eine private Sammlung, keine Meldung).
- **Datenschutz:** Die Datenschutzseite nennt Pins jetzt (Task 7.3): sichtbar für alle Angemeldeten wie Beiträge/Kommentare, Pinnen macht nichts sichtbarer, was es nicht schon war; Account-Löschung nimmt eigene Pins und fremde Pins auf die eigenen Beiträge mit, ein Pin auf einen zur Hülle gewordenen Kommentar bleibt als Zeile bestehen, wird aber nicht mehr angezeigt.

Vor dem Deployment lässt sich mit dem Backup-Ablauf oben ein Dump ziehen; nach dem Deployment reicht ein Blick auf `/healthz` und ein Pin auf einen Beitrag (Standardtab des eigenen Profils zeigt ihn dann statt des früheren Platzhalters).

## Release-Hinweise v1.4 (Kommentare)

Wie v1.3 braucht v1.4 ein **vollständiges** Deployment:

- **Migrationen:** `posts.0003_comment` bis `posts.0005_postseen` — zwei neue Tabellen (`Comment`, Task 6.1; `PostSeen`, Task 6.6) und eine Änderung an `posts_report` (`0004_report_comment`, Task 6.5: `comment` als zweites, nullbares Ziel neben `post`, s. `Report.Meta.constraints`); `posts_post` selbst unverändert. Deshalb `scripts/deploy_full.sh`, nicht `scripts/deploy.sh`. Seeds ändern sich nicht, keine neue Abhängigkeit (Kommentare sind Klartext, D-80, kein zweiter Markdown-Renderer).
- **Neue Adressen** (alle hinter Gate und Login): `/posts/<id>/comment/`, `/posts/<id>/comments/<id>/` samt `delete/`, `report/`, `report/thanks/`. `compose*.yaml`, `Dockerfile` und `Caddyfile` sind unverändert.
- **Admin:** Kommentare unter „Comments" (nur lesbar, keine `delete_selected`-Aktion — stattdessen `tombstone_selected`, siehe Task 6.5), `PostSeen` unter „Post seens" (rein informativ, kein Löschen/Ändern von Hand vorgesehen).
- **Datenschutz:** Die Datenschutzseite nennt Kommentare bereits (Task 6.3); Account-Löschung macht fremde Kommentare zu Hüllen statt sie zu entfernen (PROTECT auf `Comment.author`, D-79) — anders als bei Beiträgen und Meldungen, die mit dem Account verschwinden.

Vor dem Deployment lässt sich mit dem Backup-Ablauf oben ein Dump ziehen; nach dem Deployment reicht ein Blick auf `/healthz` und ein Kommentar unter einem Beitrag.

## Release-Hinweise v1.3 (Beiträge)

Anders als v1.2 braucht v1.3 ein **vollständiges** Deployment:

- **Migrationen:** `posts.0001_post` und `posts.0002_report` (zwei neue Tabellen, keine Änderung an bestehenden). Deshalb `scripts/deploy_full.sh`, nicht `scripts/deploy.sh`. Seeds ändern sich nicht.
- **Neue Abhängigkeit:** `markdown-it-py` (`requirements/base.txt`); sie kommt mit dem neuen Image, auf dem Server ist nichts zu installieren.
- **Neue Adressen** (alle hinter Gate und Login): `/posts/new/`, `/posts/<id>/` samt `edit/`, `delete/`, `report/`, `/u/<nickname>/posts/` und `/colors/<code>/posts/`. `compose*.yaml`, `Dockerfile` und `Caddyfile` sind unverändert.
- **Admin:** Beiträge unter „Posts", Meldungen unter „Reports" (Filter „Open/Handled", Aktion „als bearbeitet markieren"). Gemeldete Beiträge löscht die Projektinhaberin dort; die Meldungen verschwinden mit ihnen.
- **Datenschutz:** Die Datenschutzseite nennt Beiträge und Meldungen bereits; Account-Löschung entfernt beides.

Vor dem Deployment lässt sich mit dem Backup-Ablauf oben ein Dump ziehen; nach dem Deployment reicht ein Blick auf `/healthz` und ein Beitrag zu einer Kombination (Color Infos → Kombination wählen → „Write a post about this").

## Release-Hinweise v1.2 (Profil-Überarbeitung)

Für das Deployment von v1.2 ist nichts Besonderes zu tun: **keine Migrationen** (`makemigrations --check` meldet nichts, der Schema-Stand ist der von v1.1), keine neuen Abhängigkeiten, `compose*.yaml`, `Dockerfile` und `Caddyfile` unverändert — der übliche Ablauf aus „Folge-Deployments" genügt. Zwei Dinge, die auffallen können:

- **Adressen:** Die Profilseite ist jetzt `/u/<nickname>/` für die eigene Person wie für alle anderen. `/accounts/profile/` bleibt als Weiterleitung auf das eigene Profil erhalten (alte Lesezeichen funktionieren), speichert aber nichts mehr. Ändert jemand den Nickname, ändert sich die Adresse des Profils; alte Adressen führen dann zu 404.
- **Statische Dateien:** In Produktion liefert WhiteNoise sie mit Inhalts-Hash im Namen aus (`CompressedManifestStaticFilesStorage`), zwischengespeicherte Browser-Kopien der alten Stylesheets und Skripte werden also nicht weiterverwendet.

Vor dem Deployment lässt sich mit dem Backup-Ablauf oben ein Dump ziehen; nach dem Deployment reicht ein Blick auf `/healthz` und ein eigenes Profil. Die Bestandsdaten (Zuordnungen, Testverknüpfungen, Freundschaften) bleiben unangetastet — für v1.2 lokal nachgewiesen (Vorher-nachher-Vergleich, siehe `docs/ROADMAP.md`, Task 4.10).

## Fehlerbehebung

**Seite lädt, Fünfeck und Navigation sind da, aber jede Auswahl zeigt leere Inhalte:** `seed_content` wurde vergessen (siehe "Erstes Deployment" oben) — die Migrationen legen nur leere Zeilen an, den eigentlichen Content bringt erst `docker compose -f compose.yaml -f compose.prod.yaml run --rm web python manage.py seed_content --locale en`. Gegenprobe: `docker compose -f compose.yaml -f compose.prod.yaml exec web python manage.py shell -c "from apps.colors.models import ColorCombination; print(ColorCombination.objects.filter(name='').count())"` — `0` heißt durchgängig befüllt, jede andere Zahl zeigt fehlenden Content.

**`/quiz/` liefert 404:** Der Test bietet nur veröffentlichte Fragebogen-Versionen an. Gegenprobe: `docker compose -f compose.yaml -f compose.prod.yaml exec web python manage.py shell -c "from apps.quiz.models import Questionnaire; print(list(Questionnaire.objects.values_list('version', 'question_count', 'published_at')))"`
- Leere Liste: `seed_questionnaire` wurde nicht ausgeführt (siehe "Erstes Deployment").
- `published_at` ist `None`: Das eingespielte Image enthielt noch eine unveröffentlichte Seed-Datei (`"published": false`). Mit dem aktuellen Image erneut `seed_questionnaire` ausführen; die Ausgabe endet dann mit "Soeben veröffentlicht."
- Version mit `published_at` vorhanden, trotzdem 404: Der laufende `web`-Container ist älter als das Image, mit dem geseedet wurde. `docker compose -f compose.yaml -f compose.prod.yaml up -d` erneuert ihn.

**`docker compose down` bricht mit "Resource is still in use" ab:** Betrifft praktisch immer ein Netzwerk (seltener ein Volume), an dem noch ein Container hängt — auch einer außerhalb dieses Compose-Projekts.

```bash
docker network ls                          # das verdächtige Netzwerk finden
docker network inspect <netzwerk-name>      # Feld "Containers" zeigt, was noch dranhängt
docker network disconnect <netzwerk-name> <container-name>
docker compose down --remove-orphans        # danach erneut
```

**Kein Zertifikat:** Logs des Edge-Caddys (`cd /opt/server/edge && docker compose logs caddy`) — meistens entweder DNS zeigt noch nicht auf den Server, oder Port 80/443 ist von außen nicht erreichbar (Firewall, Cloud-Security-Group).

**`web` bleibt dauerhaft "unhealthy", die Seite läuft aber:** `docker inspect --format '{{json .State.Health.Log}}' <web-container>` zeigt die Ursache. Bei `HTTP Error 400` fehlt `localhost` in `ALLOWED_HOSTS` in der Server-`.env`; ergänzen, dann `docker compose -f compose.yaml -f compose.prod.yaml up -d web`.

**`web` bleibt dauerhaft "unhealthy" (SSL-Handshake-Fehler):** Vor D-52 tatsächlich passiert — der interne Healthcheck lief ohne `X-Forwarded-Proto` gegen `SECURE_SSL_REDIRECT=True` und scheiterte an einem SSL-Handshake auf einem reinen HTTP-Socket. Mit `SECURE_REDIRECT_EXEMPT` behoben; falls es doch wieder auftaucht, `docker compose -f compose.yaml -f compose.prod.yaml logs web` prüfen.
