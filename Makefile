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

.PHONY: run test check image image-run
