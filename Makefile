VERSION := $(shell node -p "JSON.parse(require('fs').readFileSync('package.json','utf8')).version")
IMAGE := devops-platform-30:$(VERSION)

run:
	PORT=8080 node src/server.js

test:
	node --test

check:
	for f in $$(git ls-files "src/*.js" "test/*.js"); do node --check "$$f"; done

image:
	docker build -t $(IMAGE) .

image-run:
	docker run --rm -p 8080:8080 $(IMAGE)

tf-check:
	terraform fmt -check -recursive terraform/
	for dir in terraform/bootstrap terraform/modules/network; do \
		(cd $$dir && terraform init -backend=false -input=false >/dev/null && terraform validate -no-color && terraform test -no-color) || exit 1; \
	done

kind-smoke:
	bash kind-smoke.sh

# IMAGE_REF is the pushed artifact to deploy, for example
# make deploy-check IMAGE_REF=ghcr.io/marioawney/devops-platform-30:sha-abc123
deploy-check:
	bash deploy.sh "$(IMAGE_REF)"

rollout-drill:
	bash rollout-drill.sh

sealed-secrets-drill:
	bash sealed-secrets-drill.sh

monitoring-drill:
	bash monitoring-drill.sh

helm-check:
	helm lint charts/task-service
	for values in "" "-f charts/task-service/values-dev.yaml" "-f charts/task-service/values-staging.yaml"; do \
		helm template task-service charts/task-service $$values > /tmp/helm-render.yaml || exit 1; \
		test -s /tmp/helm-render.yaml || { echo "empty render with $$values"; exit 1; }; \
		kubeconform -strict -summary -output text /tmp/helm-render.yaml || exit 1; \
	done

k8s-check:
	for dir in k8s/base k8s/dev k8s/staging; do \
		kustomize build $$dir > /tmp/k8s-render.yaml || exit 1; \
		test -s /tmp/k8s-render.yaml || { echo "empty render from $$dir"; exit 1; }; \
		kubeconform -strict -summary -output text /tmp/k8s-render.yaml || exit 1; \
	done

.PHONY: run test check image image-run tf-check k8s-check helm-check kind-smoke deploy-check rollout-drill sealed-secrets-drill monitoring-drill
