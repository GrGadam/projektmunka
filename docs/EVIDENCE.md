# Bizonyítékok

A parancsok és a tényleges kimenetek (2026-12-12).

## 0. Setup egy paranccsal

```bash
make bootstrap
make up
make app-status
```

Kimenet (bootstrap): `bootstrap: linux/amd64 -> .../.tools/bin`, `k3d version v5.9.0`,
`Client Version: v1.37.4`, `Terraform v1.17.3`, `Python 3.14.10` (a hoston; a konténer és a
CI 3.12-t használ).
Kimenet (`make up` vége): `Apply complete! Resources: 6 added`, majd
`deployment "mc-monitor" successfully rolled out` és `Ready.`
Kimenet (`make app-status`): `sync=Synced health=Healthy`

A `make up` a repóba nem ír: az Argo CD a `deploy/base/kustomization.yaml`-ban lévő (CI által a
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

Run: https://github.com/GrGadam/projektmunka/actions/runs/49012892309

Kimenet: `conclusion=success`, minden lépés zöld (lint, Makefile sanity, test, build, Syft SBOM,
Trivy, artifact feltöltés, GHCR login/push, manifest tag commit). A Trivy `exit-code 1` mellett fut,
tehát 0 HIGH/CRITICAL. Az artifact neve `security-reports` (`trivy-report.txt`,
`sbom.spdx.json`). A run után a bump commit `fca56e3` (`sha-a9bfb8acf844`).

```bash
gh run view 49012892309
gh run download 49012892309 -n security-reports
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

Tényleges kimenet:

```
[main 9489a32] chore: enable BAD_VERSION for bad release demo [skip ci]
    fca56e3..9489a32  main -> main

sync=Synced health=Progressing
mc-monitor-644586bd9f-9m8vk   0/1   Running   0   2s     (BAD_VERSION=1, nem Ready)
mc-monitor-7c7f4fdf86-dcbj7   1/1   Running   0   6m3s   (régi, kiszolgál)
BAD_VERSION: 1

Waiting for deployment "mc-monitor" rollout to finish: 1 old replicas are pending termination...
error: timed out waiting for the condition
make: *** [Makefile:70: rollout] Error 1                  (exit=2)

curl a Service-en: readyz=200, /servers/1/status=200      (a régi pod szolgál ki)

[main b40e942] revert: restore manifest before demo [skip ci]
sync=Synced health=Healthy
BAD_VERSION: 0
deployment "mc-monitor" successfully rolled out           (exit=0)
```

Az Argo 1-4 perc alatt syncel (poll), ezért a `make pods` / `make env-check` csak a sync
után mutatja a rossz állapotot; a korábbi, 1 perces demó ezért nem bizonyított semmit.

## 5. GitOps

```bash
make app-status
kubectl -n argocd get application mc-monitor -o jsonpath='{.status.sync.revision}'
kubectl -n mc-monitor get deploy mc-monitor -o jsonpath='{.spec.template.spec.containers[0].image}'
kubectl -n mc-monitor get pods
```

Kimenet: `sync=Synced health=Healthy`; revision a legutóbbi sync commit (a mérés idején
`7d3bb22`); image `ghcr.io/grgadam/projektmunka:sha-a9bfb8acf844`; pod `1/1 Running`.

SelfHeal (kézi drift visszaállítása):

```bash
kubectl -n mc-monitor scale deploy mc-monitor --replicas=2
kubectl -n argocd get app mc-monitor -o jsonpath='{.status.sync.status}'    # OutOfSync
sleep 15
kubectl -n mc-monitor get deploy mc-monitor -o jsonpath='{.spec.replicas}'  # 1
```

Tényleges kimenet:

```
deployment.apps/mc-monitor scaled
azonnali replicas: 2
[1] replicas=2 sync=OutOfSync
[2] replicas=1 sync=Synced
végül: 1 replicas, 1 ready   /   sync=Synced health=Healthy
```

Megjegyzés: a kézi `kubectl annotate` nem számít driftnek az Argo diffjében (extra
annotációt figyelmen kívül hagy), ezért a `scale` a helyes bizonyíték.

Környezetek (dev/prod), ugyanaz a base, két Application:

```bash
kubectl -n argocd get applications -o custom-columns=NAME:.metadata.name,PATH:.spec.source.path,SYNC:.status.sync.status,HEALTH:.status.health.status
kubectl -n mc-monitor-dev get deploy mc-monitor -o jsonpath='{range .spec.template.spec.containers[0].env[*]}{.name}={.value} {end}{"\n"}'
kubectl -n mc-monitor-dev get cronjob mc-monitor-backup -o jsonpath='{.spec.suspend}{"\n"}'
kubectl -n mc-monitor-dev get servicemonitor,prometheusrule
```

Tényleges kimenet:

```
NAME             PATH                   SYNC     HEALTH
mc-monitor       deploy/overlays/prod   Synced   Healthy
mc-monitor-dev   deploy/overlays/dev    Synced   Healthy

prod env: DB_PATH=/data/monitor.db BAD_VERSION=0 CHAOS_5XX=0 LOG_LEVEL=INFO
dev env:  CHECK_INTERVAL=60 LOG_LEVEL=DEBUG DB_PATH=/data/monitor.db BAD_VERSION=0 CHAOS_5XX=0
dev resources: {"limits":{"cpu":"200m","memory":"128Mi"},"requests":{"cpu":"20m","memory":"32Mi"}}
dev backup suspend: true
dev monitoring: No resources found in mc-monitor-dev namespace.
prod monitoring: servicemonitor/mc-monitor, prometheusrule/mc-monitor-slo
```

Mindkét környezet ugyanazt az image taget futtatja (a CI a base-ben bumpolja), ezért nincs
külön image-karbantartás.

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

Alert tüzelés (`make chaos`, majd folyamatos terhelés ~10 percig):
```bash
make chaos
make pf-prom     # külön terminál
# terhelés: curl -s -o /dev/null localhost:8000/servers/1/status   (0,4 s szünettel)
make alerts
make rollback
```

Tényleges kimenet:

```
[main 31f8d71] chore: inject 5xx for SLO alert demo [skip ci]
első kérés a Service-en: 500
10 perc folyamatos terhelés után:
  slo:http_error_ratio:5m = 0.89171974522293
  slo:http_error_ratio:1h = 0.5741710625211516
  MCApiErrorBudgetBurnFast health=ok
  MCApiErrorBudgetBurnFast firing   (activeAt 2026-12-12T19:31:03Z)

[main 7d3bb22] revert: restore manifest before demo [skip ci]
CHAOS_5XX: 0   /   sync=Synced health=Healthy
```

Megjegyzés: rövidebb (pl. 8 perces) terhelés nem elég, ha a rollout alatt a régi pod is
kiszolgál, mert az 1 órás hibaarány a 7,2%-os küszöb alatt marad. A fenti mérés 10 perc
teljes 5xx mellett készült.

Naplózás (stdout, `LOG_LEVEL`):

```bash
kubectl -n mc-monitor logs deploy/mc-monitor --tail=6
kubectl -n mc-monitor-dev logs deploy/mc-monitor --tail=8
```

Tényleges kimenet (prod, `INFO`, 30 s ciklus):

```
2026-12-12 20:45:53,916 INFO api database ready: /data/monitor.db
2026-12-12 20:45:53,916 INFO worker worker started: interval=30s timeout=3.0s
```

Dev (`DEBUG`, 60 s ciklus, a ciklus-összegzés is látszik):

```
2026-12-12 20:45:56,844 INFO api database ready: /data/monitor.db
2026-12-12 20:45:56,844 INFO worker worker started: interval=60s timeout=3.0s
2026-12-12 20:45:56,845 DEBUG worker cycle: 0 targets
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

Az `AI_AUDIT.md` sorai fájlokra és az itteni tényleges futási eredményekre hivatkoznak.
Nincs kitöltetlen helyőrző a projektben.
