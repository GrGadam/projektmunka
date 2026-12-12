# AI-audit

A projekt készítése közben felmerült javaslatok és a saját döntéseim. A „Bizonyíték” oszlop
fájlra vagy tényleges futási eredményre mutat; ahol futás kell, a parancs a
`docs/EVIDENCE.md` megfelelő szakaszában van.

## Hogyan használtam az AI-t

Az AI-t vázlattervezésre, hibakeresésre és dokumentálásra használtam; minden javaslatot
ellenőriztem, mielőtt bekerült: futással (tesztek, `terraform plan/apply`, klaszterben mért
kimenet) vagy a manifest kiolvasásával. Ami nem illett a rendszerhatárba, nem volt mérhető,
vagy plusz üzemeltetési terhet adott nulla pontért, elutasítottam (lásd a táblázat alsó részét).
Valódi tokent, jelszót vagy kulcsot nem adtam át; a `GIT_TOKEN` csak helyben, `TF_VAR_`-ként
él, a repóban nincs titok. A megoldást a `docs/ARCHITECTURE.md` és `docs/EVIDENCE.md` alapján
tudom megvédeni.

| # | Javaslat | Döntés | Indoklás | Bizonyíték |
|---|---|---|---|---|
| 1 | SSRF-védelem: a host feloldása, minden feloldott cím ellenőrzése, a ping a validált IP-re menjen | elfogadva | A hostnév újrafeloldása DNS-rebinding rést hagyna | `app/worker.py` `allowed_addresses()`; `tests/test_ssrf.py`; 422: `address 169.254.169.254 is not allowed` |
| 2 | Non-root (UID 10001), `readOnlyRootFilesystem`, `drop: ALL`, seccomp, resource limitek | elfogadva | Konténer-escape felület csökkentése; a `/data` PVC és a `/tmp` emptyDir a kivétel | `deploy/base/deployment.yaml`; `uid=10001(app)`, `touch /nope` -> `Read-only file system` |
| 3 | Image tag `sha-<commit>`, `latest` tilos; a CI bumpolja a kustomizationt | elfogadva | Reprodukálható deploy és visszagörgethető GitOps történet | `.github/workflows/ci.yml`; futó image: `ghcr.io/grgadam/projektmunka:sha-d21f54de7e31` |
| 4 | `BAD_VERSION` külön env változó, ami csak a `/readyz`-t rontja el | elfogadva | A rossz release így forgalmat sem kap, a régi pod fut tovább (`maxUnavailable: 0`) | `app/main.py` `readyz()`, `deploy/base/deployment.yaml`, `Makefile` `bad-release`; `docs/EVIDENCE.md` 4. szakasz (0/1 pod, timeout, rollback) |
| 5 | Külön `CHAOS_5XX` kapcsoló a `make chaos`-hoz a DB megölése helyett | elfogadva | DB-kiesésnél a readiness piros lesz, a pod kikerül a Service-ből, így nem keletkezik 5xx és a burn-rate alert nem tud tüzelni | `app/main.py` middleware, `Makefile` `chaos`; `docs/EVIDENCE.md` 7. szakasz (89% / 57% hibaarány, alert firing) |
| 6 | Backup a Python `sqlite3` backup API-val a `sqlite3` CLI helyett | elfogadva | Ugyanaz a `.backup` művelet, nincs plusz csomag, non-root és read-only root FS mellett is működik | `deploy/base/backup-cronjob.yaml`; `/backup/monitor-20261211T22.db`, Job `Completed` |
| 7 | `make bootstrap`: pinelt k3d/kubectl/terraform a `.tools/bin`-be, sha256 ellenőrzéssel | elfogadva | Első indítás bármilyen gépen egy paranccsal, nincs sudo és nincs verzió-drift | `scripts/bootstrap.sh`, `Makefile`; `k3d v5.9.0`, `kubectl v1.37.4`, `Terraform v1.17.3` |
| 8 | Image név és Argo repo URL származtatása a git `origin`-ból, kézi átírás helyett | elfogadva | Kiküszöböli a GHCR kisbetű-követelményét és a széttartó image neveket; a CI ugyanígy számol | `Makefile` `GIT_URL/REPO/IMAGE`, `deploy/base/kustomization.yaml`; `make urls` |
| 9 | Trivy pinelt `aquasec/trivy` image-mel, a lokális image-en (`--image-src docker`) | elfogadva | A frissen buildelt, még nem pusholt image-et kell szkennelni; nincs action-verzió feloldás és registry auth | `.github/workflows/ci.yml` |
| 10 | `apt-get upgrade` a runtime image-ben | elfogadva | A `python:3.12-slim` 13 javítható HIGH/CRITICAL csomagot hozott (apt, glibc, openssl, zlib, zstd) | `app/Dockerfile`; Trivy: 13 -> 0 HIGH/CRITICAL |
| 11 | Privát repóhoz Argo CD repository secret a Terraformból (`git_token`, `count`) | elfogadva | A token nem kerül shell történetbe, a klaszterbe kézzel nem nyúlunk, a secret csak akkor jön létre, ha kell | `infra/main.tf`, `infra/variables.tf` |
| 12 | A `make up` ne írjon a repóba: ne buildeljen/pusholjon lokális taget, a deployolt tag mindig a CI által publikált legyen | elfogadva | Tiszta gépen, írásjog nélkül is reprodukálható a setup; egy lokális tag commitolása olyan image-re mutatna, ami nincs a GHCR-ben | `Makefile` `up`/`image`, `README.md` |
| 13 | Külön dev/prod Kustomize overlay és két Argo CD Application a környezetek elkülönítésére | elfogadva | Egy base, két eltérő config; a CI egy helyen bumpolja az image taget, így a környezetek nem tudnak széttartani | `deploy/base`, `deploy/overlays/{dev,prod}`, `infra/main.tf`; `docs/EVIDENCE.md` 5. szakasz |
| 14 | Naplózás stdout-ra `LOG_LEVEL`-lel, `make logs` cél; nincs Loki/log-stack | elfogadva | Egy szolgáltatásnál a Kubernetes naplógyűjtés elég; a szint állítható, a dev DEBUG-ban fut | `app/main.py`, `app/worker.py`, `README.md`; `docs/EVIDENCE.md` 7. szakasz |
| 15 | Argo Rollouts bevezetése canary/rollbackhez | elutasítva | Egy replika, natív RollingUpdate + readiness + `git revert` lefedi a pontozást; plusz CRD és controller felesleges | `deploy/base/deployment.yaml` `strategy` |
| 16 | Helm chart a saját alkalmazásra | elutasítva | A feladat Kustomize-t ír elő; Helm csak third-party (Argo CD, kube-prometheus-stack) | `deploy/base/kustomization.yaml`, `infra/main.tf` |
| 17 | PostgreSQL + ORM + migrációs keretrendszer | elutasítva | Egy író, néhány ezer sor; az SQLite a PVC-n elég, nincs plusz StatefulSet/operator | `app/db.py` |
| 18 | Cosign image-aláírás | elutasítva | A feladat nem kéri; Trivy + SBOM + SHA tag lefedi a security pontokat | `.github/workflows/ci.yml` |
| 19 | Service mesh (Istio/Linkerd) és Vault | elutasítva | Egy szolgáltatás, nincs service-to-service titokkezelés; jelentős üzemeltetési többlet nulla pontért | rendszerhatár a `README.md`-ben |
| 20 | Külön worker Deployment vagy frontend | elutasítva | A feladat asyncio taskot ír elő az app processzén belül; a frontend nem része a pontozásnak | `app/main.py` `lifespan()`, `deploy/monitoring/grafana-dashboard.yaml` |
| 21 | Két replika a rendelkezésre állásért | elutasítva | Két író ugyanarra az SQLite fájlra RWO PVC-n nem megbízható; a feladat 1 replikát ír | `deploy/base/deployment.yaml` `replicas: 1` |
