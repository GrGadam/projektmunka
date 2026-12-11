# Bizonyítékok

Minden szakaszban a pontos parancs és a várt kimenet szerepel. A tényleges kimenet helyére
`TODO: ide másold` kerül, amíg a parancsot le nem futtattad. Kitalált kimenet nincs a fájlban.

## 0. Setup egy paranccsal

```bash
make bootstrap
make up
```

Várt a bootstrapnél: `bootstrap: linux/amd64 -> .../.tools/bin`, majd
`k3d version v5.9.0`, `Client Version: v1.37.4`, `Terraform v1.17.3`. Ha a Docker nem
használható, a szkript `MISSING docker` vagy `docker daemon not reachable` sorral, nem 0
exit kóddal áll le.

Várt a `make up`-nál: `k3d cluster create` után a klaszter létrejön, a `docker build` és a
`k3d image import` lefut, majd a `pushing image tag sha-... so Argo CD can see it` sor és egy
`chore(deploy): local image ... [skip ci]` commit, a Terraform `Apply complete!` sort ír
(namespace-ek, Argo CD, kube-prometheus-stack, Argo Application), végül
`deployment "argocd-server" successfully rolled out` és
`deployment "mc-monitor" successfully rolled out`. A végén `Ready.` sor.

```bash
kubectl -n mc-monitor get pods
kubectl -n argocd get application mc-monitor
```

Várt: `mc-monitor-... 1/1 Running`; az Application `Synced` / `Healthy`
(`make app-status`). Privát repó esetén a sync `authentication required` hibával áll, amíg
nincs `GIT_TOKEN` vagy a repó nem public; a `make up` ekkor érthető hibaüzenettel áll le.

Tényleges:
```
TODO: ide másold
```

## 1. Tesztek és lint

```bash
make lint
make test
```

Várt: `ruff` hiba nélkül lefut; a pytest `33 passed` sort ír (API folyamatok, SSRF, hibautak,
mcstatus mockolva).

A DB-kiesés hibaútja kézzel (ugyanezt fedi a `test_readyz_fails_when_database_unavailable`
és a `test_readyz_recovers_when_database_returns`):

```bash
DB_PATH=/tmp/opencode/nodb/x.db .venv/bin/python -m uvicorn app.main:app --port 8001 &
until curl -sf localhost:8001/healthz >/dev/null; do sleep 0.2; done
curl -s -o /dev/null -w '%{http_code}\n' localhost:8001/readyz    # 503
mkdir -p /tmp/opencode/nodb
curl -s -o /dev/null -w '%{http_code}\n' localhost:8001/readyz    # 200, séma újraépül
```

Várt: `503`, majd `200`; a logban két egysoros warning van traceback nélkül:
`database unavailable at startup: ...` és `check cycle skipped, database unavailable: ...`.

Tényleges:
```
TODO: ide másold
```

## 2. CI (GitHub Actions)

```bash
gh run list --workflow=ci.yml --limit 1
gh run view <run-id>
gh run download <run-id> -n security-reports
```

Várt: zöld job; a lépések sorrendje lint -> test -> build -> Trivy -> Syft -> artifact
feltöltés -> GHCR push `sha-<commit>` taggel -> `deploy/kustomization.yaml` commit.
A letöltött artifactban `trivy-report.txt` és `sbom.spdx.json` van, utóbbi SPDX JSON
(`"spdxVersion": "SPDX-2.3"`).

Tényleges:
```
TODO: ide másold
```

## 3. Artifact és security

Nem root és read-only root FS:

```bash
POD=$(kubectl -n mc-monitor get pod -l app.kubernetes.io/name=mc-monitor -o jsonpath='{.items[0].metadata.name}')
kubectl -n mc-monitor exec $POD -- id
kubectl -n mc-monitor exec $POD -- sh -c 'touch /nope' ; echo "exit=$?"
kubectl -n mc-monitor get deploy mc-monitor -o jsonpath='{.spec.template.spec.containers[0].resources}'
kubectl -n mc-monitor get deploy mc-monitor -o jsonpath='{.spec.template.spec.containers[0].securityContext}'
```

Várt: `uid=10001` (nem 0); a `/nope` írás nem 0 exit kóddal bukik
(`Read-only file system`, vagy `Permission denied`, ha a fájlrendszer nem read-only);
a resources JSON-ban request és limit is szerepel; a securityContext-ben
`readOnlyRootFilesystem: true` és `allowPrivilegeEscalation: false`.

Tényleges:
```
TODO: ide másold
```

SSRF:

```bash
curl -s -o /dev/null -w '%{http_code}\n' -X POST localhost:8000/servers \
  -H 'content-type: application/json' -d '{"host":"127.0.0.1","port":25565}'
```

Várt: `422`.

Tényleges:
```
TODO: ide másold
```

## 4. Deployment és rollback (bad release)

```bash
make bad-release
kubectl -n mc-monitor rollout status deploy/mc-monitor --timeout=120s ; echo "exit=$?"
kubectl -n mc-monitor get pods -l app.kubernetes.io/name=mc-monitor
curl -s -o /dev/null -w '%{http_code}\n' localhost:8000/readyz
kubectl -n argocd get application mc-monitor -o jsonpath='{.status.sync.status} {.status.health.status}{"\n"}'
```

Várt: a `rollout status` timeout-tal és nem 0 exit kóddal áll le; két pod látszik, a új
`0/1 Running` (readiness 500 miatt nem Ready), a régi `1/1 Running`; az API továbbra is
kiszolgál (a `/readyz` a port-forwardon a régi podot éri el, `200`).

```bash
make rollback
kubectl -n mc-monitor rollout status deploy/mc-monitor --timeout=180s
kubectl -n mc-monitor get pods -l app.kubernetes.io/name=mc-monitor
```

Várt: a `git revert` commit után Argo CD visszasyncolja a jó manifestet, a rollout lezárul
(`successfully rolled out`), egy `1/1 Running` pod marad. A bad-release és a rollback commit
`[skip ci]`-t tartalmaz, ezért a CI nem tesz rá plusz commitot, és a `git revert HEAD`
pontosan a rossz commitot vonja vissza.

Tényleges:
```
TODO: ide másold
```

## 5. GitOps

```bash
kubectl -n argocd get application mc-monitor -o yaml | grep -A3 syncPolicy
kubectl -n argocd get application mc-monitor -o jsonpath='{.status.sync.status} {.status.health.status}{"\n"}'
kubectl -n mc-monitor annotate deploy mc-monitor demo=drift --overwrite
sleep 180
kubectl -n mc-monitor get deploy mc-monitor -o jsonpath='{.metadata.annotations.demo}{"\n"}'
```

Várt: `automated`, `prune: true`, `selfHeal: true`; a státusz `Synced Healthy`; a kézi
annotációt a selfHeal törli (üres kimenet), tehát a klaszter a repóból él.

Tényleges:
```
TODO: ide másold
```

## 6. IaC idempotencia

```bash
cd infra && terraform apply -auto-approve -input=false
```

Várt: a második futás végén `No changes. Your infrastructure matches the configuration.`

Tényleges:
```
TODO: ide másold
```

## 7. Megfigyelhetőség, SLO, chaos

Metrikák:

```bash
curl -s localhost:8000/metrics | grep -E '^mc_(server_up|players_online|ping_latency_seconds)'
```

Várt: `mc_server_up{server="..."} 1` (vagy 0), `mc_players_online{...}`,
`mc_ping_latency_seconds{...}` sorok.

Alert és dashboard:

```bash
make chaos
kubectl -n monitoring port-forward svc/kube-prometheus-stack-prometheus 9090:9090
curl -s localhost:9090/api/v1/alerts | jq '.data.alerts[] | {name:.labels.alertname,state:.state}'
```

Várt: kb. 6-8 perc után az `MCApiErrorBudgetBurnFast` alert `firing` állapotban jelenik meg
(5 perces és 1 órás hibaarány is 14,4x budget felett). A Grafana `Minecraft Server Monitor`
dashboardján a hibaarány panel 100% körül van, a kérés/perc panel nulla felé esik a
`/servers*` hibák miatt, a p99 latency panel a hibaválaszok sebességét mutatja.

Tényleges:
```
TODO: ide másold
```

Visszaállítás: `make rollback`.

## 8. Backup és restore (RPO/RTO)

```bash
make backup
POD=$(kubectl -n mc-monitor get pod -l app.kubernetes.io/name=mc-monitor -o jsonpath='{.items[0].metadata.name}')
kubectl -n mc-monitor exec $POD -- ls -l /backup
kubectl -n mc-monitor exec $POD -- python -c \
  "import sqlite3; print(sqlite3.connect('/data/monitor.db').execute('select count(*) from checks').fetchone())"
make restore
kubectl -n mc-monitor exec $POD -- python -c \
  "import sqlite3; print(sqlite3.connect('/data/monitor.db').execute('select count(*) from checks').fetchone())"
```

Várt: a CronJob logja `restored` nélkül, csendben fut, a `/backup` alatt
`monitor-YYYYMMDDTHH.db` fájl keletkezik. A `make restore` kimenete tartalmazza a
`restored /backup/monitor-....db` sort és a `time` által mért `real` értéket (RTO mérés).
A visszaállítás után a `checks` tábla sorszáma megegyezik a backup előttivel.

Tényleges:
```
TODO: ide másold
```

## 9. AI-audit hivatkozások

A `AI_AUDIT.md` sorai fájlokra hivatkoznak. A futási bizonyítékot igénylő sorok
(2., 7. tétel) a 3. és 4. szakasz parancsaival igazolhatók, a `TODO` helyek kitöltése után.
