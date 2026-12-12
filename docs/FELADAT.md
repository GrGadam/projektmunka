# Feladatkiírás

A kurzus projektfeladatának szövege, hogy a repóban is meglegyen (a `README.md` a projekt
saját leírása). A pontozás után egy táblázat mutatja, hol teljesül az egyes elemek.

## Téma

Minecraft (Java Edition) szerverfigyelő. A felhasználó megad egy `host:port` címet, a rendszer
időzítve lepingeli (Server List Ping), elmenti az eredményt, és lekérdezhető: él-e a szerver,
hányan vannak rajta, késleltetés, verzió.

## Kötelező rendszerhatár

- Belépési pont: HTTP API
- Perzisztens állapot: SQLite, PVC-n
- Háttérmunka: 30 másodpercenként pingelő worker (asyncio task az app processzén belül)
- Külső integráció: a figyelt Minecraft szerverek
- Legalább 3 felhasználói folyamat, köztük hibaút:
  1. `POST /servers {"host","port"}` -> szerver felvétele
  2. `GET /servers/{id}/status` -> up/down, players_online, players_max, latency_ms, version
  3. Hibaút: érvénytelen vagy tiltott host -> 422; DB nem elérhető -> 503 és `/readyz` fail;
     a célszerver nem válaszol -> status "down" (ez nem hiba)
- Továbbá: `GET /servers/{id}/history`, `GET /healthz`, `GET /readyz`, `GET /metrics`
- Automatikus teszt és reprodukálható üzemeltetés

## Fix stack

Python 3.12, FastAPI, mcstatus, prometheus_client, sqlite3 (stdlib), pytest, ruff.
Docker multi-stage, nem root user. GitHub + GitHub Actions, image a GHCR-be.
Trivy, Syft (SBOM). Lokális Kubernetes: k3d. Kustomize (nincs Helm a saját appra).
Argo CD. Terraform (kubernetes + helm provider). kube-prometheus-stack. Makefile.

## Biztonság (SSRF)

A host feloldása után utasítsd el a loopback, privát (10/8, 172.16/12, 192.168/16),
link-local és metadata (169.254/16) címeket. Ping timeout 3 mp, legfeljebb 20 célpont.
Teszt is legyen rá.

## Metrikák

`mc_server_up{server}`, `mc_players_online{server}`, `mc_ping_latency_seconds{server}`,
`http_requests_total{status}`, `http_request_duration_seconds`,
`mc_check_cycles_total{result}` (a worker ciklusai).

## Repo-struktúra

```
app/            main.py, worker.py, db.py, requirements.txt, Dockerfile
tests/          pytest (API folyamatok + SSRF + hibaút, a mcstatus mockolva)
deploy/         Kustomize base: deployment (readiness /readyz, liveness /healthz, 1 replika,
                rolling update), service, pvc, backup cronjob, ServiceMonitor, PrometheusRule
infra/          Terraform: namespace, Argo CD, kube-prometheus-stack, Argo Application
                (deploy/ útvonalra mutat)
.github/workflows/ci.yml
Makefile
README.md
AI_AUDIT.md
docs/EVIDENCE.md
```

## Pontozás

Alap (10 pont):

1. **Rendszerhatár (5)**: a fenti API, worker, SQLite, 3 folyamat, a README-ben egy rövid
   szöveges architektúra-ábra (ASCII).
2. **Setup és repo (5)**: `make up` egy parancsból felhúzza a k3d klasztert, a Terraformot és
   az Argo CD-t; `make test`, `make down`. README: előfeltételek + 5 lépéses indítás.

Szállítás (25 pont):

3. **CI (9)**: egyetlen workflow: ruff lint, pytest, docker build, Trivy scan
   (HIGH/CRITICAL esetén bukjon), Syft SBOM, push GHCR-be `sha-<commit>` taggel. A CI utolsó
   lépése a `deploy/base/kustomization.yaml` image tagjének frissítése és commitolása (GitOps trigger).
4. **Artifact/security (7)**: Trivy riport és SBOM artifactként feltöltve, nem root konténer,
   `readOnlyRootFilesystem` (a `/data` PVC kivételével), resource limitek, SHA tag (nincs
   `latest`), SSRF védelem. Cosign nem kell.
5. **Deployment/rollback (9)**: rolling update + readiness probe. `BAD_VERSION` env változó,
   amitől a `/readyz` 500-at ad; a rossz release így nem kap forgalmat és a régi pod fut
   tovább. Rollback: `git revert` a manifest commitra, az Argo CD visszaállítja. A Makefile-ban
   `make bad-release` és `make rollback`. A `docs/EVIDENCE.md`-ben a lépések és a várt kimenet.

Üzemeltetés (21 pont):

6. **GitOps (5)**: Argo CD Application automated sync + selfHeal + prune, forrás: ez a repo
   `deploy/` útvonala. A klaszterbe kézzel nem nyúlunk.
7. **IaC (5)**: Terraform telepíti a namespace-eket, az Argo CD-t és a kube-prometheus-stack-et,
   valamint az Argo Application-t. `terraform apply` idempotens.
8. **Obs/SLO (7)**: Grafana dashboard JSON (ConfigMap a `deploy/`-ban): kérésszám, hibaarány,
   p99 latency, `mc_players_online`. SLO-k: (a) az API kérések 99,5%-a nem 5xx, (b) 99%-a
   500 ms alatt, (c) a worker ciklusok 99%-a sikeres. Egy multi-window burn-rate PrometheusRule
   alert az (a) SLO-ra. SLO dokumentum a README-ben (cél, SLI, hibakeret). `make chaos`:
   hibainjektálás, a várt alert és a `docs/EVIDENCE.md` leírása.
9. **Recovery (4)**: CronJob óránként `sqlite3 .backup` egy külön PVC-re. `make backup` és
   `make restore` (adat törlése, visszaállítás backupból, RTO mérése `time`-mal). RPO és RTO
   cél a README-ben.

10. **AI-audit (4)**: `AI_AUDIT.md` táblázat: # | javaslat | döntés (elfogadva/elutasítva) |
    indoklás | bizonyíték (fájl/commit/parancs kimenet). Legalább 3 elfogadott és 3 elutasított
    tétel; a bizonyíték oszlop üres ott, ahol futtatás kell.

## Hol teljesül

| # | Elem | Fájl |
|---|---|---|
| 1 | Rendszerhatár, architektúra ábra | `app/main.py`, `app/worker.py`, `app/db.py`, `README.md` |
| 2 | `make up/test/down`, indítás | `Makefile`, `README.md` |
| 3 | CI workflow | `.github/workflows/ci.yml` |
| 4 | Artifact/security | `ci.yml`, `deploy/base/deployment.yaml`, `app/worker.py`, `tests/test_ssrf.py` |
| 5 | Bad release, rollback | `deploy/base/deployment.yaml`, `app/main.py`, `Makefile`, `docs/EVIDENCE.md` |
| 6 | GitOps | `infra/argocd-application.yaml`, `deploy/base/kustomization.yaml` |
| 7 | IaC | `infra/*.tf` |
| 8 | Obs/SLO, chaos | `deploy/monitoring/grafana-dashboard.yaml`, `deploy/monitoring/prometheusrule.yaml`, `deploy/monitoring/servicemonitor.yaml`, `README.md`, `Makefile` |
| 9 | Recovery | `deploy/base/backup-cronjob.yaml`, `Makefile`, `README.md`, `docs/EVIDENCE.md` |
| 10 | AI-audit | `AI_AUDIT.md` |
