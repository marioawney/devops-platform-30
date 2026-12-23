run:
	PORT=8080 node src/server.js

test:
	node --test

check:
	for f in $$(git ls-files "src/*.js" "test/*.js"); do node --check "$$f"; done

image:
	docker build -t devops-platform-30:local .

image-run:
	docker run --rm -p 8080:8080 devops-platform-30:local

tf-check:
	terraform fmt -check -recursive terraform/
	for dir in terraform/bootstrap terraform/modules/network; do \
		(cd $$dir && terraform init -backend=false -input=false >/dev/null && terraform validate -no-color && terraform test -no-color) || exit 1; \
	done

k8s-check:
	for dir in k8s/base k8s/overlays/dev k8s/overlays/staging; do \
		kustomize build $$dir | kubeconform -strict -summary -output text - || exit 1; \
	done

.PHONY: run test check image image-run tf-check k8s-check
