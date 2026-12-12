SHELL := /bin/bash
TOOLS := $(CURDIR)/.tools/bin
export PATH := $(TOOLS):$(PATH)

CLUSTER ?= mc-monitor
NS ?= mc-monitor
APP ?= mc-monitor
# Derived from the git origin, so a fresh clone needs no manual editing.
GIT_URL ?= $(shell git remote get-url origin 2>/dev/null)
REPO_HTTPS := $(shell printf '%s' '$(GIT_URL)' | sed -E 's#^git@([^:]+):#https://\1/#')
REPO ?= $(shell printf '%s' '$(REPO_HTTPS)' | sed -E 's#^https?://[^/]+/##; s#\.git$$##; s#/$$##')
IMAGE ?= ghcr.io/$(shell printf '%s' '$(REPO)' | tr '[:upper:]' '[:lower:]')
# Content based, so re-running `make up` with unchanged app code is a no-op (no commit churn).
TAG ?= sha-$(shell cat app/*.py app/requirements.txt app/Dockerfile | git hash-object --stdin | cut -c1-12)
PY := $(if $(wildcard .venv/bin/python),.venv/bin/python,python3)
GIT_TOKEN ?=
SYNC_WAIT ?= 300

.PHONY: bootstrap up down deps test lint image cluster terraform sync port-forward \
        argocd-password bad-release rollback chaos backup restore restore-apply urls app-status \
        pods rollout env-check pf-api pf-prom pf-grafana alerts kubeconfig logs

# First run on any machine: pinned k3d/kubectl/terraform into .tools/bin + test deps.
bootstrap:
	./scripts/bootstrap.sh
	$(MAKE) deps

# One command: k3d cluster, local image, Terraform (Argo CD + monitoring), sync wait.
# One command: k3d cluster, Terraform (Argo CD + monitoring), then Argo CD deploys the
# image tag committed in deploy/ (published to GHCR by CI). No repo write needed.
up: bootstrap cluster terraform sync
	@echo "Ready. Argo CD UI: make port-forward  |  admin password: make argocd-password"

urls:
	@echo "origin   = $(GIT_URL)"
	@echo "git url  = $(REPO_HTTPS)"
	@echo "image    = $(IMAGE)"
	@echo "tag      = $(TAG)"

cluster:
	@k3d cluster list --no-headers 2>/dev/null | awk '{print $$1}' | grep -qx '$(CLUSTER)' \
		|| k3d cluster create $(CLUSTER) --agents 1 --wait

# Local debug only: build the image and import it into k3d. It does NOT change the deployed
# tag; the cluster keeps running what Argo CD deploys from deploy/ (CI-published image).
image:
	@test -n "$(REPO)" || { echo "No git origin. Run: git remote add origin git@github.com:<user>/<repo>.git"; exit 1; }
	docker build -f app/Dockerfile -t $(IMAGE):$(TAG) .
	k3d image import -c $(CLUSTER) $(IMAGE):$(TAG)
	@echo "imported $(IMAGE):$(TAG) locally; the deployed tag is still the one in deploy/base/kustomization.yaml"

kubeconfig:
	@k3d kubeconfig write $(CLUSTER) >/dev/null && echo "kubeconfig refreshed for $(CLUSTER)"

terraform:
	cd infra && terraform init -input=false && \
		TF_VAR_git_token='$(GIT_TOKEN)' \
		terraform apply -auto-approve -input=false $(if $(REPO_HTTPS),-var='git_repo_url=$(REPO_HTTPS)',)

app-status:
	@kubectl -n argocd get application $(APP) \
		-o jsonpath='sync={.status.sync.status} health={.status.health.status}{"\n"}'
	@kubectl -n argocd get application $(APP) \
		-o jsonpath='{range .status.conditions[*]}{.type}: {.message}{"\n"}{end}'

# kubectl without touching your shell PATH (works in fish too).
pods:
	kubectl -n $(NS) get pods -o wide

rollout:
	kubectl -n $(NS) rollout status deploy/mc-monitor --timeout=120s

env-check:
	@echo "image:       $$(kubectl -n $(NS) get deploy mc-monitor -o jsonpath='{.spec.template.spec.containers[0].image}')"
	@echo "BAD_VERSION: $$(kubectl -n $(NS) get deploy mc-monitor -o jsonpath='{.spec.template.spec.containers[0].env[?(@.name=="BAD_VERSION")].value}')"
	@echo "CHAOS_5XX:   $$(kubectl -n $(NS) get deploy mc-monitor -o jsonpath='{.spec.template.spec.containers[0].env[?(@.name=="CHAOS_5XX")].value}')"

pf-api:
	kubectl -n $(NS) port-forward svc/mc-monitor 8000:80

pf-prom:
	kubectl -n monitoring port-forward svc/kube-prometheus-stack-prometheus 9090:9090

pf-grafana:
	kubectl -n monitoring port-forward svc/kube-prometheus-stack-grafana 3000:80

alerts:
	@curl -s localhost:9090/api/v1/alerts \
		| tr ',' '\n' | grep -E '"alertname"|"state"' | sed 's/[{}" ]//g' | paste - -

# App logs (stdout). Dev: make logs NS=mc-monitor-dev
logs:
	kubectl -n $(NS) logs deploy/mc-monitor --tail=50 -f

sync:
	kubectl -n argocd rollout status deploy/argocd-server --timeout=600s
	@tries=$$(( $(SYNC_WAIT) / 5 )); i=0; \
	while [ $$i -lt $$tries ]; do \
		i=$$((i + 1)); \
		if kubectl -n $(NS) get deploy mc-monitor >/dev/null 2>&1; then exit 0; fi; \
		if [ $$i -eq $$tries ]; then \
			echo "ERROR: Argo CD did not create deploy/mc-monitor within $(SYNC_WAIT)s."; \
			$(MAKE) -s app-status || true; \
			echo "Private repo? Re-run: make up GIT_TOKEN=<github PAT with contents:read>"; \
			echo "or make the GitHub repo public; a failing sync says 'authentication required'."; \
			exit 1; \
		fi; \
		sleep 5; \
	done
	@kubectl -n $(NS) rollout status deploy/mc-monitor --timeout=180s || { \
		echo "--- pods:"; kubectl -n $(NS) get pods; \
		echo "ImagePullBackOff? A deploy/ tag image-e nincs a GHCR-ben (várd meg a CI-t), vagy a package privát."; \
		exit 1; }

down:
	k3d cluster delete $(CLUSTER)

deps:
	test -x .venv/bin/python || python3 -m venv .venv
	.venv/bin/pip install -q -r app/requirements.txt pytest httpx ruff

test:
	$(PY) -m pytest -q

lint:
	$(PY) -m ruff check app tests

port-forward:
	kubectl -n argocd port-forward svc/argocd-server 8080:80

argocd-password:
	@kubectl -n argocd get secret argocd-initial-admin-secret \
		-o jsonpath='{.data.password}' | base64 -d; echo

# Bad release: BAD_VERSION=1 -> /readyz 500 -> new pod never Ready, old pod keeps serving.
# [skip ci] keeps the CI from adding commits on top, so `git revert HEAD` reverts exactly this one.
bad-release:
	sed -i.bak -e '/name: BAD_VERSION/ {' -e 'n' -e 's/value: "0"/value: "1"/' -e '}' deploy/base/deployment.yaml && rm -f deploy/base/deployment.yaml.bak
	git commit -m "chore: enable BAD_VERSION for bad release demo [skip ci]" -- deploy/base/deployment.yaml
	git push
	@echo "Rollout stuck, old pod still serving. Revert with: make rollback"

rollback:
	git revert --no-edit HEAD
	git commit --amend -m "revert: restore manifest before demo [skip ci]"
	git push
	@echo "Argo CD syncs the good manifest back (same image tag, no CI run)."

# Chaos: 500s on /servers* with readiness green, so the SLO burn-rate alert can fire.
chaos:
	sed -i.bak -e '/name: CHAOS_5XX/ {' -e 'n' -e 's/value: "0"/value: "1"/' -e '}' deploy/base/deployment.yaml && rm -f deploy/base/deployment.yaml.bak
	git commit -m "chore: inject 5xx for SLO alert demo [skip ci]" -- deploy/base/deployment.yaml
	git push
	@echo "MCApiErrorBudgetBurnFast fires after ~8-10 min of sustained 5xx traffic. Revert with: make rollback"

backup:
	kubectl -n $(NS) create job --from=cronjob/mc-monitor-backup backup-manual-$$(date +%s)
	kubectl -n $(NS) wait --for=condition=complete --timeout=180s job --all

restore:
	@echo "RTO measurement (delete data, restore from newest backup):"
	@time $(MAKE) -s restore-apply

restore-apply:
	@POD=$$(kubectl -n $(NS) get pod -l app.kubernetes.io/name=mc-monitor \
		-o jsonpath='{.items[0].metadata.name}'); \
	kubectl -n $(NS) exec $$POD -- python -c "import glob,os,shutil,sqlite3; src=max(glob.glob('/backup/monitor-*.db')); shutil.copyfile(src,'/data/r.db'); c=sqlite3.connect('/data/r.db'); assert c.execute('PRAGMA quick_check').fetchall()==[('ok',)]; c.close(); [os.remove(p) for p in ('/data/monitor.db','/data/monitor.db-journal') if os.path.exists(p)]; os.replace('/data/r.db','/data/monitor.db'); print('restored',src)"
