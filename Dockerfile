# syntax=docker/dockerfile:1

FROM node:22-alpine AS runtime

# The service has no runtime dependencies yet: it uses only the Node standard
# library, so the image is the runtime plus the source. When dependencies
# arrive, add a build stage that runs `npm ci` and copy node_modules from it.
WORKDIR /app

ENV NODE_ENV=production \
    PORT=8080

RUN addgroup -S app && adduser -S -G app -h /app app

COPY --chown=app:app package.json ./
COPY --chown=app:app src ./src

USER app

EXPOSE 8080

CMD ["node", "src/server.js"]
