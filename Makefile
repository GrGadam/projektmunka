SHELL := /bin/bash
CLUSTER ?= mc-monitor
NS ?= mc-monitor
IMAGE ?= ghcr.io/change-me/mc-monitor
TAG ?= sha-$(shell git rev-parse --short=12 HEAD 2>/dev/null || echo dev)
PY := $(if $(wildcard .venv/bin/python),.venv/bin/python,python3)

.PHONY: up down deps test lint image cluster terraform sync port-forward argocd-password \
        bad-release rollback chaos backup restore restore-apply

# One command: k3d cluster, local image, Terraform (Argo CD + monitoring), sync wait.
up: cluster image terraform sync
	@echo "Ready. Argo CD UI: make port-forward  |  admin password: make argocd-password"

cluster:
	k3d cluster create $(CLUSTER) --agents 1 --wait

image:
	docker build -f app/Dockerfile -t $(IMAGE):$(TAG) .
	k3d image import -c $(CLUSTER) $(IMAGE):$(TAG)
	sed -i -E 's|newTag: .*|newTag: $(TAG)|' deploy/kustomization.yaml

terraform:
	cd infra && terraform init -input=false && terraform apply -auto-approve -input=false

sync:
	kubectl -n argocd rollout status deploy/argocd-server --timeout=600s
	kubectl -n $(NS) rollout status deploy/mc-monitor --timeout=300s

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
	sed -i '/name: BAD_VERSION/{n;s/value: "0"/value: "1"/}' deploy/deployment.yaml
	git commit -m "chore: enable BAD_VERSION for bad release demo [skip ci]" -- deploy/deployment.yaml
	git push
	@echo "Rollout stuck, old pod still serving. Revert with: make rollback"

rollback:
	git revert --no-edit HEAD
	git commit --amend -m "revert: restore manifest before demo [skip ci]"
	git push
	@echo "Argo CD syncs the good manifest back (same image tag, no CI run)."

# Chaos: 500s on /servers* with readiness green, so the SLO burn-rate alert can fire.
chaos:
	sed -i '/name: CHAOS_5XX/{n;s/value: "0"/value: "1"/}' deploy/deployment.yaml
	git commit -m "chore: inject 5xx for SLO alert demo [skip ci]" -- deploy/deployment.yaml
	git push
	@echo "MCApiErrorBudgetBurnFast fires after ~6-8 min. Revert with: make rollback"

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
