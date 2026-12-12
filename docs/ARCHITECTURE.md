# Architektúra és döntések

Egy szolgáltatás, három idővonal: HTTP kérés, 30 másodperces worker ciklus, GitOps sync.
A részletes bizonyítékok a `docs/EVIDENCE.md`-ben, a döntések táblázata az `AI_AUDIT.md`-ben.

## Komponensek

| Komponens | Szerep | Hol |
|---|---|---|
| FastAPI app | HTTP API, readiness/liveness, metrikák | `app/main.py` |
| asyncio worker | 30 s-onként Server List Ping, eredmény mentése | `app/worker.py` |
| SQLite | szerverek + mérések, egy író | `app/db.py`, `/data` PVC |
| Backup CronJob | óránkénti `sqlite3` backup külön PVC-re | `deploy/base/backup-cronjob.yaml` |
| Argo CD | Gitben tárolt kívánt állapot, automated sync + selfHeal + prune | `infra/`, `deploy/overlays/` |
| kube-prometheus-stack | scrape, szabályok, alert, Grafana | `deploy/monitoring/` |
| Terraform | klaszter-szintű alap (namespace-ek, Argo CD, monitoring, Application-ök) | `infra/` |

## Adatfolyam

```
POST /servers ──► validáció (SSRF, limit) ──► INSERT servers
worker ciklus ──► getaddrinfo + cím-ellenőrzés ──► mcstatus ping (validált IP, 3 s)
              ──► INSERT checks ──► gauges (up, players, latency)
GET /status   ──► servers + utolsó checks
GET /history  ──► utolsó N checks
/metrics      ──► prometheus_client registry
CronJob       ──► sqlite3 backup API ──► /backup/monitor-YYYYMMDDTHH.db
```

Az adatmodell két tábla: `servers(id, host, port, created_at)` egyedi `(host, port)` kulccsal,
és `checks(server_id, checked_at, up, players_online, players_max, latency_ms, version)`.
A ping a feloldott, ellenőrzött IP-re megy (nem a hostnévre), ez zárja a DNS-rebinding rést.

## Környezetek

```
deploy/base/        közös manifestek (deployment, service, pvc, backup cronjob, image tag)
deploy/monitoring/  ServiceMonitor, PrometheusRule, Grafana dashboard (prod-only)
deploy/overlays/
  prod/             base + monitoring, namespace mc-monitor
  dev/              base, namespace mc-monitor-dev, CHECK_INTERVAL=60, LOG_LEVEL=DEBUG,
                    kisebb resource-ok, felfüggesztett backup
```

Két Argo CD Application (`mc-monitor`, `mc-monitor-dev`), ugyanarra a base-re, ugyanarra az
image tagre. Az image taget a CI a `deploy/base/kustomization.yaml`-ban bumpolja, ezért a két
környezet nem tud széttartani. A dev környezet szándékosan „eldobható”: nincs backup és
nincs saját monitoring, így a chaos/betöltés nem szennyezi a prod SLO-t.

## Kulcsdöntések és trade-offok

| Döntés | Miért | Mit ad fel |
|---|---|---|
| SQLite egy PVC-n, egy replika | a feladat mérete néhány ezer sor; nincs plusz StatefulSet/operator | horizontális skálázás, több író |
| Worker az app processzén belül (asyncio) | kisebb rendszerhatár, egy deploy egység | worker és API együtt skálázódik/áll le |
| Kustomize base + overlay, nem Helm | a saját apphoz elég, a környezetek kis eltéréssel írhatók le | nincs chart-verziózás a saját appra |
| Argo CD `automated` + `selfHeal` + `prune` | a klaszter a repóból él, kézi drift visszaáll | minden változás commitot igényel |
| Terraform + `kubectl_manifest` az Application-re | a CRD csak a Helm release után létezik | plusz provider |
| Python `sqlite3` backup API a CLI helyett | nincs plusz csomag, non-root és read-only root FS mellett is megy | nem szó szerinti `sqlite3 .backup` CLI |
| Trivy pinelt image-mel, lokális image-en | a még nem pusholt image-et kell szkennelni | nincs `trivy-action` |
| `sha-<commit>` tag, nincs `latest` | reprodukálható deploy, visszagörgethető | régi tagok gyűlnek a GHCR-ben |
| Naplózás stdout + `LOG_LEVEL` | a Kubernetes amúgy is gyűjti; nincs plusz log-stack | nincs kereshető, hosszú távú log |

## Meghibásodási módok

| Hiba | Viselkedés |
|---|---|
| Célszerver nem válaszol | `up=false`, a ciklus sikeres marad, az API 200-at ad |
| DB nem elérhető | adat-végpontok 503, `/readyz` 503, pod kikerül a Service-ből |
| DB visszatér | `/readyz` újraépíti a sémát, restart nem kell |
| Rossz release (`BAD_VERSION=1`) | `/readyz` 500, az új pod nem kap forgalmat, a régi fut tovább |
| 5xx (`CHAOS_5XX=1`) | readiness zöld, a burn-rate alert tüzel |
| Adatvesztés | `make restore` a legfrissebb backupból, mért RTO ~0,3 s |
