# syntax=docker/dockerfile:1

# Dependencies are installed in a throwaway stage. The final image gets the
# resolved tree and nothing else: no npm, no package manager, no build tools.
FROM node:22-bookworm-slim AS deps

WORKDIR /app
COPY package.json package-lock.json ./
RUN npm ci --omit=dev && npm cache clean --force

# Distroless Node 22 on Debian 13, running as the nonroot user the image
# already provides. There is no shell and no package manager in the final
# image, which removes the npm tree the Alpine base carried and most of what an
# attacker could use after a foothold.
FROM gcr.io/distroless/nodejs22-debian13:nonroot AS runtime

WORKDIR /app

ENV NODE_ENV=production \
    PORT=8080

COPY --chown=65532:65532 package.json ./
COPY --chown=65532:65532 --from=deps /app/node_modules ./node_modules
COPY --chown=65532:65532 src ./src
# The alert webhook receiver runs from this image with a different entry point.
COPY --chown=65532:65532 alert-sink.js ./alert-sink.js

# Numeric, because the orchestrator cannot resolve a name and because
# runAsNonRoot needs a number it can compare against zero.
USER 65532:65532

EXPOSE 8080

# The distroless node image already has node as its entrypoint, so this is the
# script argument, not a command.
CMD ["src/server.js"]
