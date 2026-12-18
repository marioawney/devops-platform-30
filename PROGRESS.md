# Progress log

One entry per day: what that day added, why it is there, and how I checked it.
Newest day last, so the file reads as the build happened.

## Day 1, 18 December 2026

**What I added**

- The service: `src/server.js` and `src/app.js` answer `/healthz`, `/readyz`,
  `/api/v1/info` and a small tasks API (`GET /api/v1/tasks`,
  `POST /api/v1/tasks`, `GET /api/v1/tasks/{id}`), all in plain Node with no
  runtime dependencies.
- `src/logger.js` writes one JSON object per request, including the request id,
  the path, the status and the duration, so the logs are already parseable when
  a collector shows up later.
- Graceful shutdown on `SIGTERM` with a 10 second ceiling, because Kubernetes
  will send exactly that signal and I do not want a half finished request
  dropped during a rollout.
- `src/tasks.js` holds the tasks in memory behind a small store class. It is
  the seam where Postgres goes on a later day without touching the routes.
- 12 tests in `test/app.test.js` on the built in test runner, one fresh server
  per test, covering the routes, the validation errors, the 404s, the 405s and
  the request id behaviour.
- A `Dockerfile` on `node:22-alpine` that runs as a non-root user, and a
  `Makefile` with run, test, check and image targets.
- CI on every push and pull request: syntax check, tests, then a container
  image build with layer caching.
- This README with the whole 30 day plan, so the direction is visible from the
  first commit instead of appearing at the end.

**Why**

Every later day needs the same thing to exist first: something that starts,
answers a health check and can be built into an image. I also wanted the
pipeline to exist from commit one. A pipeline added at the end of a project
never gets the same treatment as one that has been red on every push since the
first day.

**How I checked it**

- `npm test` on Node 22.24.0: 12 pass, 0 fail.
- Ran the server on port 8099 and called every endpoint with curl: `/healthz`
  returned 200 with a request id header, the info endpoint reported version
  0.1.0, creating a task returned 201, listing returned the same task, a
  malformed body returned 400.
- Sent `SIGTERM` and the process logged `server.stopped` and exited with code 0.
- Docker is not installed on the machine I write this on, so the image build is
  checked by CI rather than by me locally.
