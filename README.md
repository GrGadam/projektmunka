# Minecraft szerverfigyelő

Minecraft Java Edition szerverek állapotát figyelő szolgáltatás. A felhasználó felvesz egy
`host:port` címet, a háttérworker 30 másodpercenként Server List Pinget küld, az eredmény
SQLite-ba kerül, és HTTP API-n lekérdezhető: él-e a szerver, hányan vannak rajta, mennyi a
késleltetés, milyen verziót futtat.

További dokumentáció: `docs/ARCHITECTURE.md` (komponensek, adatfolyam, döntések),
`docs/FELADAT.md` (a kiírás és a pontozás), `AI_AUDIT.md` (döntések),
`docs/EVIDENCE.md` (futási bizonyítékok).

## Architektúra

```
                 HTTP (JSON)
   kliens  -------------------------+
                                    v
                     +----------------------------------+
                     | FastAPI app (1 pod, non-root)     |
                     |                                  |
                     |  POST /servers                   |
                     |  GET  /servers/{id}/status       |
                     |  GET  /servers/{id}/history      |
                     |  GET  /healthz /readyz /metrics  |
                     |                                  |
                     |  asyncio worker (30 s, in-process)|
                     |        |                         |
                     |        v           +-----------+ |
                     |  mcstatus ping --> | SQLite    | |
                     +--------|-----------| /data PVC | |
                              |           +-----------+ |
                              v                 ^         |
              +----------------------+          |         |
              | Minecraft szerverek  |     CronJob (1h)  |
              | (publikus host:port) |     backup PVC    |
              +----------------------+

  kube-prometheus-stack: ServiceMonitor (/metrics) + PrometheusRule (burn-rate alert)
  Grafana dashboard: ConfigMap -> sidecar
  Argo CD: git repo deploy/overlays/{prod,dev} -> klaszter (automated, selfHeal, prune)
  Kustomize: deploy/base + deploy/overlays/{dev,prod}; prod = base + monitoring
  Terraform: namespace-ek, Argo CD, kube-prometheus-stack, két Argo Application
```

Rendszerhatár: HTTP API a belépési pont, SQLite a PVC-n a perzisztens állapot, a worker az
app processzén belüli asyncio task, a külső integráció a figyelt Minecraft szerverek.

## API

| Metódus | Útvonal | Leírás | Hibák |
|---|---|---|---|
| POST | `/servers` | `{"host","port"}` felvétele | 422 érvénytelen/tiltott host, 409 már figyelt, 503 DB hiba |
| GET | `/servers/{id}/status` | utolsó ping: `up`, `players_online`, `players_max`, `latency_ms`, `version` | 404, 503 |
| GET | `/servers/{id}/history?limit=50` | utolsó mérések | 404, 503 |
| GET | `/healthz` | liveness, függőség nélkül | – |
| GET | `/readyz` | readiness: DB elérhető és `BAD_VERSION=0` | 503 DB hiba, 500 `BAD_VERSION=1` |
| GET | `/metrics` | Prometheus formátum | – |

Ha a célszerver nem válaszol, az **nem hiba**: a mérés `up=false` lesz, az API 200-at ad.

### Felhasználói folyamatok

1. **Szerver felvétele:** `POST /servers {"host","port"}` -> `201 {"id":...}`. A hostot
   feloldjuk és ellenőrizzük; a 20. célpont után `422`.
2. **Állapot lekérdezése:** `GET /servers/{id}/status` -> `up`, `players_online`,
   `players_max`, `latency_ms`, `version`; a worker 30 s-onként frissíti.
3. **Hibaút:** érvénytelen vagy tiltott host -> `422`; DB nem elérhető -> `503` és
   `/readyz` is elbukik; a célszerver nem válaszol -> `200` + `up=false`. Ha a DB később
   visszatér, a `/readyz` újraépíti a sémát, pod restart nem kell.

### Biztonság (SSRF)

A hostot a felvételkor és pingeléskor is feloldjuk (`socket.getaddrinfo`), és minden feloldott
címet ellenőrzünk. Elutasítjuk a loopback, privát (10/8, 172.16/12, 192.168/16, fc00::/7),
link-local, multicast, reserved és unspecified címeket (ez lefedi a 169.254/16 metadata
tartományt is). A ping a validált IP-re megy, nem a hostnévre. Ping timeout 3 s, legfeljebb
20 célpont. Az IPv6 literál host nem támogatott (a `host` mező sima hostnév vagy IPv4).

### Metrikák

`mc_server_up{server}`, `mc_players_online{server}`, `mc_ping_latency_seconds{server}`,
`http_requests_total{status}`, `http_request_duration_seconds{path}`,
`mc_check_cycles_total{result}`.

### Naplózás

A napló a konténer stdout/stderr-re megy, a Kubernetes gyűjti; külön log-stack nincs
(egy szolgáltatásnál nem indokolt). Formátum:
`2026-12-12 20:45:53,916 INFO api database ready: /data/monitor.db`.
A szintet a `LOG_LEVEL` env adja (alap `INFO`, a dev overlay `DEBUG`).

- Induláskor: `database ready: <path>` vagy `database unavailable at startup: ...`
- Worker: `worker started: interval=30s timeout=3.0s`; hibás ping: `ping <host>:<port> failed: ...`
- Ciklus-összegzés `DEBUG` szinten: `cycle: N targets` (csak a dev környezetben látszik)
- Nem kerül naplóba jelszó, token vagy teljes kérés-body

Olvasás: `make logs` (prod), `make logs NS=mc-monitor-dev` (dev), vagy
`kubectl -n mc-monitor logs deploy/mc-monitor --tail=50`.

## Előfeltételek

- Docker (működő daemon) – ezt a bootstrap nem tudja telepíteni
- **Python 3.12+** a hoston: a konténer `python:3.12-slim`, a CI is 3.12. A host Python kell a
  `make deps` / `make test` futtatásához és a bootstrap Terraform zip-kicsomagolásához
  (a `scripts/bootstrap.sh` ellenőrzi a verziót).
- git, make. macOS-en **GNU make** kell (`brew install make`), utána `gmake` a `make` helyett;
  Python: `brew install python@3.12`. A k3d-hez Docker Desktop. A Makefile hordozható
  (`sed -i.bak`, nincs `seq`), a bootstrap letölti a darwin/arm64 binárisokat is.
- GitHub repó `origin` remote-mal, már pusholva (Argo CD onnan húz)
- a repó **public**, vagy privát esetén `GIT_TOKEN` (fine-grained PAT, `Contents: read-only`)
  a `make up`-hoz
- a `deploy/base/kustomization.yaml`-ban lévő tag image-e elérhető a GHCR-ből (a CI tölti fel;
  a package legyen public, vagy imagePullSecret kell a klaszterben)

A többi CLI-t (`k3d`, `kubectl`, `terraform`) a `make bootstrap` letölti a `.tools/bin`-be:
pinelt verziók, sha256 ellenőrzés, root nélkül, idempotensen. A `Makefile` a `.tools/bin`-t
a PATH elejére teszi, tehát a `make` célok mindig ezt használják. Kézi `kubectl`hez:
bash/zsh `export PATH="$PWD/.tools/bin:$PATH"`, fish `fish_add_path $PWD/.tools/bin`
(vagy használd a `make` célokat: `pods`, `rollout`, `pf-api`). Helm CLI nem kell, a chartokat
a Terraform helm provider telepíti.

Kézi átírás nincs: a `make up` az `origin` remote-ból származtatja az image nevet (kisbetűs
GHCR útvonal) és az Argo CD repo URL-t. Ellenőrzés: `make urls`. Felülírás kellős esetben:
`IMAGE=... GIT_URL=... make up`.

## Indítás 5 lépésben

1. `make up` – bootstrap (k3d/kubectl/terraform a `.tools/bin`-be), k3d klaszter, Terraform
   (namespace-ek, Argo CD, kube-prometheus-stack, Argo Application), majd megvárja, hogy az
   Argo CD deployolja a repóban lévő image taget a GHCR-ből. A repóba nem ír és nem pushol,
   így tiszta gépen, írásjog nélkül is lefut.
2. `make argocd-password` – kiírja az Argo CD admin jelszót.
3. `make port-forward` – Argo CD UI a http://localhost:8080 címen.
4. `kubectl -n mc-monitor port-forward svc/mc-monitor 8000:80` – API lokálisan.
5. `curl -X POST localhost:8000/servers -H 'content-type: application/json' -d '{"host":"play.cubecraft.net","port":25565}'`

A fenti `play.cubecraft.net:25565` egy létező Java Edition szerver, csak példa: **ide mindig
egy létező szerver `host:port` címe kell**. A dokumentációban és a tesztfixture-ökben szereplő
`mc.example.com` csak placeholder (a tesztekben a DNS mockolt), éles kéréshez nem használható.

Leállítás: `make down`.

### Privát repó

Az Argo CD-nek klónozni kell a repót. Két út:

1. Repó public: GitHub -> Settings -> General -> Change visibility -> Public, majd
   `make sync`.
2. Privát marad: adj meg egy fine-grained PAT-et (`Contents: read-only`, csak erre a repóra):

```bash
read -rsp 'GitHub token: ' GIT_TOKEN; echo
make up GIT_TOKEN="$GIT_TOKEN"
```

A tokenből a Terraform Argo CD repository secretet készít (`repo-mc-monitor`), a klaszterbe
kézzel nem kell nyúlni. A token a lokális `infra/terraform.tfstate`-be kerül (gitignore-olt).

Ha a sync elakad, `make app-status` kiírja az Argo feltétel üzenetét; `authentication required`
= hiányzó repo hitelesítés.

Tesztek: `make deps` egyszer, utána `make test` (33 teszt, mcstatus mockolva), lint: `make lint`.
A tesztek lefedik a felvétel/status/history folyamatokat (201, 404, 409, 20 célpont limit), a
SSRF-védelmet (9 tiltott cím, feloldhatatlan host, hibás host/port, vegyes DNS-válasz) és a
hibautakat (DB kiesés 503 + readyz recovery, `BAD_VERSION` 500, `CHAOS_5XX` 500).

## Fontosabb make célok

| Cél | Mit csinál |
|---|---|
| `make bootstrap` | pinelt k3d/kubectl/terraform a `.tools/bin`-be + `.venv` (első futás) |
| `make urls` | kiírja az `origin`-ból származtatott git URL-t, image nevet, taget |
| `make app-status` | Argo Application sync/health állapot + feltétel üzenetek |
| `make pods` / `make rollout` / `make env-check` | podok, rollout állapot, `BAD_VERSION`/`CHAOS_5XX` értékek |
| `make logs` | az app naplója (`--tail=50 -f`); dev: `NS=mc-monitor-dev` |
| `make pf-api` / `make pf-prom` / `make pf-grafana` | port-forward az API-hoz, Prometheushoz, Grafanához |
| `make alerts` | a Prometheus aktuális alertjei (a `pf-prom` mellett) |
| `make up` / `make down` | klaszter + Terraform + Argo CD ki-/bekapcsolás (a repóban lévő image taggel) |
| `make image` | lokális debug: image build + k3d import; a deployolt taget nem változtatja |
| `make kubeconfig` | a k3d kubeconfig újraírása (újraindítás után elavult port esetén) |
| `make test` / `make lint` | pytest / ruff |
| `make bad-release` | `BAD_VERSION=1` commit -> readiness 500, rollout beragad |
| `make rollback` | `git revert` az utolsó manifest commitra, Argo CD visszaállít |
| `make chaos` | `CHAOS_5XX=1` commit -> 5xx a `/servers*` végpontokon, readiness zöld |
| `make backup` | kézi backup Job a CronJob sablonból |
| `make restore` | adat törlése + visszaállítás a legfrissebb backupból, RTO mérés |

A célok `NS=` és `APP=` változóval a dev környezetre is futtathatók:
`make pods NS=mc-monitor-dev`, `make app-status APP=mc-monitor-dev`,
`make logs NS=mc-monitor-dev`.

## Környezetek (dev/prod)

Két környezet, ugyanabból a Kustomize base-ből, két Argo CD Application-nel:

| | prod | dev |
|---|---|---|
| Argo Application / namespace | `mc-monitor` / `mc-monitor` | `mc-monitor-dev` / `mc-monitor-dev` |
| Argo path | `deploy/overlays/prod` | `deploy/overlays/dev` |
| manifest | base + monitoring | base |
| worker ciklus | 30 s | 60 s (`CHECK_INTERVAL=60`) |
| log szint | `INFO` | `DEBUG` |
| resource | 50m/64Mi – 500m/256Mi | 20m/32Mi – 200m/128Mi |
| backup | óránkénti CronJob | felfüggesztve |
| monitoring | ServiceMonitor + PrometheusRule + dashboard | nincs (a prod stack figyeli) |

Mindkettő ugyanazt az image taget használja (a CI a `deploy/base/kustomization.yaml`-ban
bumpolja), ezért a környezetek nem tudnak széttartani. A dev szándékosan eldobható: nincs
backup, így a kísérletezés nem szennyezi a prod SLO-t.

```bash
make pods NS=mc-monitor-dev
make logs NS=mc-monitor-dev
make app-status APP=mc-monitor-dev
```

## Demók (bizonyítékokhoz)

A `make bad-release`, `make chaos` és `make rollback` a repóba commitol és pushol
(`[skip ci]`-vel), ezért ezekhez írásjog kell a repóra. A `make up` nem ír a repóba.

Rossz release: a `/readyz` 500 miatt az új pod nem kap forgalmat, a régi fut tovább.

```bash
make bad-release
make app-status     # 1-3 perc múlva sync=Synced, health=Progressing/Degraded
make pods           # új pod 0/1, régi 1/1 Running
make env-check      # BAD_VERSION: 1
make rollout        # timeout, exit 1 <- ez a várt eredmény
make rollback
make rollout        # successfully rolled out
```

Chaos: 5xx a `/servers*` végpontokon, readiness közben zöld, ezért a burn-rate alert tud
tüzelni. Folyamatos terhelés kell hozzá (pl. `curl` ciklusban), és a visszaállítás előtt
várd meg a ~8-10 percet.

```bash
make chaos
make pf-prom        # külön terminál
# külön terminál: while true; do curl -s -o /dev/null localhost:8000/servers/1/status; sleep 0.4; done
make alerts         # MCApiErrorBudgetBurnFast firing
make rollback
```

Mentés és helyreállítás:

```bash
make backup
make restore        # kiírja a restored ... sort és a time által mért RTO-t
```

## GitOps

Az Argo CD Application a repó `deploy/` útvonalát figyeli (`automated` sync, `selfHeal`,
`prune`). A klaszterbe kézzel nem nyúlunk: minden változás commit. A CI utolsó lépése a
`deploy/base/kustomization.yaml` `newName`/`newTag` frissítése (`ghcr.io/<repo>`, `sha-<commit>`
értékre), ez indítja a syncet; a commit üzenete `[skip ci]`-t tartalmaz, így a CI nem indít
végtelen commit-ciklust.

A `make bad-release`, `make chaos` és `make rollback` szintén csak commitol és pushol
(`[skip ci]`-vel), a klasztert nem piszkálja.

A deployolt image tagje mindig a repóban van: a CI írja a `sha-<commit>` taget a
`deploy/base/kustomization.yaml`-ba, az Argo CD pedig ezt deployolja a GHCR-ből. Ezért a `make up`
tiszta gépen is működik írásjog nélkül; a `make image` csak lokális debug (build + k3d import),
a deployolt taget nem változtatja. Ha a CI közben commitolt, a következő `make up` előtt
`git pull --rebase`.

## SLO-k

| # | Cél | SLI | Hibakeret (30 nap) |
|---|---|---|---|
| a | Az API kérések 99,5%-a nem 5xx | `1 - rate(http_requests_total{status=~"5.."}) / rate(http_requests_total)` | 0,5% ≈ 3,6 óra |
| b | A kérések 99%-a 500 ms alatt | `histogram_quantile(0.99, rate(http_request_duration_seconds_bucket[5m]))` | 1% ≈ 7,2 óra |
| c | A worker ciklusok 99%-a sikeres | `rate(mc_check_cycles_total{result="ok"}) / rate(mc_check_cycles_total)` | 1% ≈ 7,2 óra |

Az (a) SLO-ra multi-window burn-rate alert fut (`MCApiErrorBudgetBurnFast`): 5 perces és
1 órás hibaarány is 14,4x budget felett 2 percig -> critical. A hibakeret 14,4x-os égetése
kb. 50 perc alatt használja el az 1 órás budgetet.

## Mentés és helyreállítás

- RPO: **1 óra** (óránkénti CronJob, 7 napos retention).
- RTO: **10 perc** (a mért restore jellemzően másodpercek; a `make restore` `time`-mal méri).
- A backup a `mc-monitor-backup` PVC-re kerül, a CronJob a Python `sqlite3` backup API-t
  használja (a `.backup` művelettel ekvivalens, nem kell CLI a image-be).

## Hibakeresés

| Tünet | Megoldás |
|---|---|
| `kubectl` `connection refused`, `0.0.0.0:<port>` | k3d újraindítás után elavult kubeconfig: `make kubeconfig` |
| `ImagePullBackOff` | a `deploy/` tag image-e nincs a GHCR-ben: várd meg a CI-t, vagy tedd publikussá a package-et |
| Argo `authentication required` | privát repó: `make up GIT_TOKEN=...`, vagy tedd publická a repót |
| `terraform` `chart version not found` | a `infra/variables.tf` chart verziói; a jelenlegi értékekkel a `terraform apply` lefutott |
| `make bootstrap`: `MISSING docker` | a Docker nem telepíthető bootstrapből; indítsd el a daemont |
| `make test`: `No module named pytest` | `make deps` |
| `make bad-release` push rejected | nincs írásjog/upstream; `git pull --rebase`, majd újra |

## Korlátok

- Egy replika: az SQLite egyszerű, egy írót feltételez.
- Nincs hitelesítés: a feladat nem kéri, a szolgáltatás klaszter-belső.
- A `host` mező IPv6 literált nem fogad el.
