# Bizonyítékok

A parancsok és a tényleges kimenetek. Ahol a futás még nem történt meg (interaktív demók),
ott `TODO: ide másold` áll, a várt kimenet mellett.

## 0. Setup egy paranccsal

```bash
make bootstrap
make up
make app-status
```

Kimenet (bootstrap): `bootstrap: linux/amd64 -> .../.tools/bin`, `k3d version v5.9.0`,
`Client Version: v1.37.4`, `Terraform v1.17.3`.
Kimenet (`make up` vége): `Apply complete! Resources: 6 added`, majd
`deployment "mc-monitor" successfully rolled out` és `Ready.`
Kimenet (`make app-status`): `sync=Synced health=Healthy`

A `make up` a repóba nem ír: az Argo CD a `deploy/kustomization.yaml`-ban lévő (CI által a
GHCR-be töltött) image taget deployolja, ezért írásjog nélküli tiszta gépen is lefut.

## 1. Tesztek és lint

```bash
make lint
make test
```

Kimenet: `All checks passed!` és `33 passed`.

Automatikusan bizonyított felhasználói út (a CI-ban is ez fut): a `TestClient` a valódi
ASGI appot és a valódi SQLite-ot használja, csak a Minecraft szerver van mockolva.

- `test_add_server_then_status_and_history`: POST -> 201, worker ciklus -> status `up:true`
  players/latency/version, history 2 elem
- `test_unreachable_target_is_down_not_error`: nincs válasz -> `up:false`, HTTP 200
- `test_forbidden_address_rejected`: 9 tiltott cím -> 422
- `test_readyz_fails_when_database_unavailable`: DB kiesés -> 503, `/readyz` 503

DB-kiesés hibaútja (ugyanezt fedi két teszt):

```bash
DB_PATH=/tmp/opencode/nodb/x.db .venv/bin/python -m uvicorn app.main:app --port 8001 &
until curl -sf localhost:8001/healthz >/dev/null; do sleep 0.2; done
curl -s -o /dev/null -w '%{http_code}\n' localhost:8001/readyz    # 503
mkdir -p /tmp/opencode/nodb
curl -s -o /dev/null -w '%{http_code}\n' localhost:8001/readyz    # 200
```

Kimenet: `503`, majd `200`; a logban két egysoros warning, traceback nélkül
(`database unavailable at startup: ...`, `check cycle skipped, database unavailable: ...`).

## 2. CI

Run: https://github.com/GrGadam/projektmunka/actions/runs/48887080045

Kimenet: `conclusion=success`, minden lépés zöld (lint, test, build, Syft SBOM, Trivy,
artifact feltöltés, GHCR login/push, manifest tag commit). A Trivy `exit-code 1` mellett fut,
tehát 0 HIGH/CRITICAL. Az artifact neve `security-reports` (`trivy-report.txt`,
`sbom.spdx.json`).

```bash
gh run view 48887080045
gh run download 48887080045 -n security-reports
```

## 3. Security

```bash
kubectl -n mc-monitor exec deploy/mc-monitor -- id
kubectl -n mc-monitor exec deploy/mc-monitor -- sh -c 'touch /nope'
kubectl -n mc-monitor get deploy mc-monitor -o jsonpath='{.spec.template.spec.containers[0].securityContext}'
kubectl -n mc-monitor get deploy mc-monitor -o jsonpath='{.spec.template.spec.containers[0].resources}'
```

Kimenet:

```
uid=10001(app) gid=10001(app) groups=10001(app)
touch: cannot touch '/nope': Read-only file system        (exit 1)
{"allowPrivilegeEscalation":false,"capabilities":{"drop":["ALL"]},"readOnlyRootFilesystem":true}
{"limits":{"cpu":"500m","memory":"256Mi"},"requests":{"cpu":"50m","memory":"64Mi"}}
```

SSRF:

```bash
curl -s -X POST localhost:8000/servers -H 'content-type: application/json' \
  -d '{"host":"169.254.169.254"}'
```

Kimenet: `{"detail":"address 169.254.169.254 is not allowed"}` (HTTP 422).

## 4. Rossz release és rollback

```bash
make bad-release
make app-status     # várj: sync=Synced, health=Progressing/Degraded
make pods           # új pod 0/1, régi 1/1
make env-check      # BAD_VERSION: 1
make rollout        # 120s után timeout, exit 1
make rollback
make app-status     # várj: sync=Synced
make rollout        # successfully rolled out
make env-check      # BAD_VERSION: 0
```

Várt: a rossz pod nem lesz Ready (readiness 500), ezért nem kap forgalmat; a régi pod
kiszolgál (`maxUnavailable: 0`). A rollback után a rollout lezárul.

Kimenet:
```
TODO: ide másold
```

## 5. GitOps

```bash
make app-status
kubectl -n argocd get application mc-monitor -o jsonpath='{.status.sync.revision}'
kubectl -n mc-monitor get deploy mc-monitor -o jsonpath='{.spec.template.spec.containers[0].image}'
kubectl -n mc-monitor get pods
```

Kimenet: `sync=Synced health=Healthy`; revision a legutóbbi CI bump commit; image
`ghcr.io/grgadam/projektmunka:sha-<commit>` (a futás idején `sha-bd6c750fd1b9`); pod
`1/1 Running`.

SelfHeal (opcionális):

```bash
kubectl -n mc-monitor annotate deploy mc-monitor demo=drift --overwrite
sleep 180
kubectl -n mc-monitor get deploy mc-monitor -o jsonpath='{.metadata.annotations.demo}'   # üres
```

Kimenet:
```
TODO: ide másold
```

## 6. IaC idempotencia

```bash
cd infra && terraform apply -auto-approve -input=false
```

Kimenet: `No changes. Your infrastructure matches the configuration.`

## 7. Megfigyelhetőség és SLO

```bash
kubectl -n monitoring port-forward svc/kube-prometheus-stack-prometheus 9090:9090
curl -s 'localhost:9090/api/v1/query?query=up%7Bnamespace%3D%22mc-monitor%22%7D'
curl -s 'localhost:9090/api/v1/rules?type=alert' | grep -o MCApiErrorBudgetBurnFast
```

Kimenet: `up{...,"job":"mc-monitor","namespace":"mc-monitor",...} 1`; a
`MCApiErrorBudgetBurnFast` szabály betöltve. Az app metrikái:

```
mc_server_up{server="play.cubecraft.net:25565"} 1.0
mc_players_online{server="play.cubecraft.net:25565"} 982.0
mc_ping_latency_seconds{server="play.cubecraft.net:25565"} 0.0251
```

Grafana: `kubectl -n mc-monitor get configmap mc-monitor-dashboard -o jsonpath='{.metadata.labels}'`
-> `{"grafana_dashboard":"1"}`, a dashboard a `Minecraft Server Monitor` néven jelenik meg.

Alert tüzelés (`make chaos` után ~6-8 perc):

```bash
make chaos
make pf-prom     # külön terminál
make alerts      # MCApiErrorBudgetBurnFast ... firing
make rollback
```

Kimenet:
```
TODO: ide másold
```

## 8. Backup és restore

```bash
make backup
kubectl -n mc-monitor exec deploy/mc-monitor -- ls -l /backup
make restore
```

Kimenet: a backup Job `Completed`; `/backup/monitor-20261211T22.db` és
`/backup/monitor-20261212T16.db` (óránkénti CronJob, a fájlnév UTC óra);
`restored /backup/monitor-20261211T22.db`, `real 0m0.311s` (RTO-mérés).

## 9. AI-audit

Az `AI_AUDIT.md` sorai fájlokra és az itteni futási eredményekre hivatkoznak. A két `TODO`
(4. és 7. szakasz) kitöltése után minden hivatkozás valós kimenetre mutat.
