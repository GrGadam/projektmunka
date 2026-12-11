# Minecraft szerverfigyelő

Minecraft Java Edition szerverek állapotát figyelő szolgáltatás. A felhasználó felvesz egy
`host:port` címet, a háttérworker 30 másodpercenként Server List Pinget küld, az eredmény
SQLite-ba kerül, és HTTP API-n lekérdezhető: él-e a szerver, hányan vannak rajta, mennyi a
késleltetés, milyen verziót futtat.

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
  Argo CD: git repo deploy/ -> klaszter (automated sync, selfHeal, prune)
  Terraform: namespace-ek, Argo CD, kube-prometheus-stack, Argo Application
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

## Előfeltételek

- Docker (működő daemon)
- k3d, kubectl, Helm 3, Terraform >= 1.6
- make, Python 3.12 (csak a tesztekhez)
- GitHub repó (a CI és az Argo CD miatt), a GHCR csomag olvasható a klaszterből
- Az `infra/variables.tf` `git_repo_url` értéke a saját repó legyen (`CHANGE_ME` helyett),
  és a `Makefile` / `deploy/` image neve is a saját GHCR útvonal.
- A repó már fent van a GitHubon, **mielőtt** a `make up` lefut (Argo CD onnan húz).
- Tesztekhez egyszer: `make deps` (létrehozza a `.venv`-et a szükséges csomagokkal).

## Indítás 5 lépésben

1. `make up` – létrehozza a k3d klasztert, felépíti és importálja az image-et, lefuttatja a
   Terraformot (namespace-ek, Argo CD, kube-prometheus-stack, Argo Application), majd megvárja
   a rolloutot.
2. `make argocd-password` – kiírja az Argo CD admin jelszót.
3. `make port-forward` – Argo CD UI a http://localhost:8080 címen.
4. `kubectl -n mc-monitor port-forward svc/mc-monitor 8000:80` – API lokálisan.
5. `curl -X POST localhost:8000/servers -H 'content-type: application/json' -d '{"host":"mc.example.com","port":25565}'`

Leállítás: `make down`.

Tesztek: `make deps` egyszer, utána `make test` (33 teszt, mcstatus mockolva), lint: `make lint`.

## Fontosabb make célok

| Cél | Mit csinál |
|---|---|
| `make up` / `make down` | klaszter + image + Terraform + Argo CD ki-/bekapcsolás |
| `make test` / `make lint` | pytest / ruff |
| `make bad-release` | `BAD_VERSION=1` commit -> readiness 500, rollout beragad |
| `make rollback` | `git revert` az utolsó manifest commitra, Argo CD visszaállít |
| `make chaos` | `CHAOS_5XX=1` commit -> 5xx a `/servers*` végpontokon, readiness zöld |
| `make backup` | kézi backup Job a CronJob sablonból |
| `make restore` | adat törlése + visszaállítás a legfrissebb backupból, RTO mérés |

## GitOps

Az Argo CD Application a repó `deploy/` útvonalát figyeli (`automated` sync, `selfHeal`,
`prune`). A klaszterbe kézzel nem nyúlunk: minden változás commit. A CI utolsó lépése a
`deploy/kustomization.yaml` `newTag` frissítése `sha-<commit>` értékre, ez indítja a syncet;
a commit üzenete `[skip ci]`-t tartalmaz, így a CI nem indít végtelen commit-ciklust.

A `make bad-release`, `make chaos` és `make rollback` szintén csak commitol és pushol
(`[skip ci]`-vel), a klasztert nem piszkálja. A `make up` a helyi image tagjére állítja a
`newTag`-et a munkakönyvtárban; ezt a CI felülírja a következő pushnál.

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

## Korlátok

- Egy replika: az SQLite egyszerű, egy írót feltételez.
- Nincs hitelesítés: a feladat nem kéri, a szolgáltatás klaszter-belső.
- A `host` mező IPv6 literált nem fogad el.
