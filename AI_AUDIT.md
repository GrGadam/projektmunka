# AI-audit

A beadandó készítése közben felmerült javaslatok és a saját döntéseim. A "bizonyíték"
oszlopban fájlhivatkozás vagy a futtatandó parancs szerepel; ahol futási eredmény kell, ott
`TODO: ide másold` áll, és a pontos parancs a `docs/EVIDENCE.md` megfelelő szakaszában van.

| # | Javaslat | Döntés | Indoklás | Bizonyíték |
|---|---|---|---|---|
| 1 | SSRF-védelem: a host feloldása után minden cím ellenőrzése, a ping a validált IP-re menjen | elfogadva | A feladat kifejezetten kéri; a hostnév újrafeloldása DNS-rebinding rést hagyna | `app/worker.py` `allowed_addresses()`, `tests/test_ssrf.py` (9 tiltott cím) |
| 2 | `readOnlyRootFilesystem: true`, non-root UID 10001, `drop: ALL`, seccomp RuntimeDefault | elfogadva | Konténer-escape felület csökkentése; a `/data` PVC és a `/tmp` emptyDir a kivétel | `deploy/deployment.yaml`; futási igazolás: `docs/EVIDENCE.md` 3. szakasz, TODO |
| 3 | Image tag `sha-<commit>`, `latest` tilos | elfogadva | Reprodukálható deploy és visszagörgethető GitOps történet | `.github/workflows/ci.yml`, `deploy/kustomization.yaml` `newTag` |
| 4 | Az Argo Application létrehozása `kubectl_manifest`-tel (alekc/kubectl provider), nem `kubernetes_manifest`-tel | elfogadva | A `kubernetes_manifest` plan időben bukik, mert az Application CRD csak az argo-cd Helm release után létezik | `infra/main.tf`, `infra/providers.tf` |
| 5 | Backup a Python `sqlite3` backup API-val a `sqlite3` CLI helyett | elfogadva | Ugyanaz a `.backup` művelet, nem kell plusz csomag a runtime image-be, non-root és read-only root FS mellett is működik | `deploy/backup-cronjob.yaml` |
| 6 | Külön `CHAOS_5XX` kapcsoló a `make chaos`-hoz (DB megölése helyett) | elfogadva | Ha a DB-t öljük, a readiness piros lesz, a pod kikerül a Service-ből, így nem keletkezik 5xx és a burn-rate alert nem tud tüzelni. A `CHAOS_5XX` 500-at ad, de `/readyz` zöld marad | `app/main.py` middleware, `Makefile` `chaos` |
| 7 | `BAD_VERSION` külön env változó, ami csak a `/readyz`-t rontja el | elfogadva | A rossz release így forgalmat sem kap, a régi pod fut tovább (maxUnavailable: 0) | `app/main.py` `readyz()`, `deploy/deployment.yaml`, `docs/EVIDENCE.md` 4. szakasz, TODO |
| 8 | Argo Rollouts bevezetése a canary/rollbackhez | elutasítva | Egy replika, natív RollingUpdate + readiness + `git revert` lefedi a pontozást; plusz CRD és controller felesleges | `deploy/deployment.yaml` `strategy` |
| 9 | Helm chart a saját alkalmazásra | elutasítva | A feladat Kustomize-t ír elő a saját appra; Helm csak third-party (Argo CD, kube-prometheus-stack) | `deploy/kustomization.yaml`, `infra/main.tf` |
| 10 | PostgreSQL + ORM + migrációs keretrendszer | elutasítva | Egy író, néhány ezer sor; az SQLite a PVC-n elég, nincs plusz StatefulSet/operator | `app/db.py` |
| 11 | Cosign image-aláírás | elutasítva | A feladat kifejezetten nem kéri; Trivy + SBOM + SHA tag lefedi a security pontokat | `.github/workflows/ci.yml` |
| 12 | Service mesh (Istio/Linkerd) és Vault | elutasítva | Egy szolgáltatás, nincs service-to-service titokkezelés; jelentős üzemeltetési többlet nulla pontért | rendszerhatár a `README.md`-ben |
| 13 | A worker külön Deploymentbe szervezése | elutasítva | A feladat asyncio taskot ír elő az app processzén belül; külön szolgáltatás növelné a rendszerhatárt | `app/main.py` `lifespan()`, `app/worker.py` |
| 14 | Frontend ( dashboard UI ) a lekérdezésekhez | elutasítva | Nem része a pontozásnak, a Grafana dashboard fedi a vizualizációt | `deploy/grafana-dashboard.yaml` |
| 15 | Két replika a rendelkezésre állásért | elutasítva | Két író ugyanarra az SQLite fájlra RWO PVC-n nem működik megbízhatóan; a feladat 1 replikát ír | `deploy/deployment.yaml` `replicas: 1` |
| 16 | Pinelt CLI binárisok `.tools/bin`-be, sha256 ellenőrzéssel, root nélkül, `make bootstrap` célból | elfogadva | Első indítás bármilyen gépen egy paranccsal, nincs sudo, nincs verzió-drift a gépek között; a Docker marad az egyetlen kézi előfeltétel | `scripts/bootstrap.sh`, `Makefile` |
| 17 | Helm CLI kivétele az előfeltételekből | elfogadva | A chartokat a Terraform helm provider telepíti; a `make` egyetlen célja sem hív `helm` binárist | `infra/main.tf`, `README.md` |
| 18 | Kézi image/repo átírás helyett származtatás a git `origin` remote-ból | elfogadva | Kiküszöböli a GHCR kisbetű-követelményét és a széttartó image neveket (a CI is `${GITHUB_REPOSITORY,,}`-ból számol); egy forrás az igazság | `Makefile` `GIT_URL/REPO/IMAGE`, `deploy/kustomization.yaml` |
| 19 | Privát repóhoz Argo CD repository secret a Terraformból (`git_token` változó), nem kézi `kubectl create secret` | elfogadva | A token nem kerül shell történetbe (`TF_VAR_`), a klasszterbe kézzel nem nyúlunk, és a secret csak akkor jön létre, ha kell (`count`) | `infra/main.tf`, `infra/variables.tf`, `README.md` |
| 20 | A sync hiba előtti várakozás + Argo feltétel kiírása a `make sync`-ben | elfogadva | A „deployment not found” helyett azonnal a valódi ok (`authentication required`) és a javítás látszik | `Makefile` `sync`, `app-status` |
| 21 | Trivy a `trivy-action` helyett pinelt `aquasec/trivy` image-mel, `--image-src docker` | elfogadva | A frissen buildelt, még nem pusholt image-et kell szkennelni; a `docker run` determinisztikus, nincs action-verzió feloldás és nincs registry auth | `.github/workflows/ci.yml` |
| 22 | `apt-get upgrade` a runtime image-ben | elfogadva | A `python:3.12-slim` 13 javítható HIGH/CRITICAL csomagot hozott (apt, glibc, openssl, zlib, zstd); a frissítés után a Trivy 0 találat, a gate zöld marad | `app/Dockerfile`, `docs/EVIDENCE.md` 2. szakasz |
