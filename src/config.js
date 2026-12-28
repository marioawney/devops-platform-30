import { readFileSync } from 'node:fs';

const pkg = JSON.parse(readFileSync(new URL('../package.json', import.meta.url), 'utf8'));

function positiveInt(value, fallback) {
  const parsed = Number.parseInt(value ?? '', 10);
  return Number.isFinite(parsed) && parsed > 0 ? parsed : fallback;
}

export const config = {
  service: process.env.SERVICE_NAME ?? pkg.name,
  version: process.env.SERVICE_VERSION ?? pkg.version,
  port: positiveInt(process.env.PORT, 8080),
  host: process.env.HOST ?? '0.0.0.0',
  shutdownTimeoutMs: positiveInt(process.env.SHUTDOWN_TIMEOUT_MS, 10000),
  maxBodyBytes: positiveInt(process.env.MAX_BODY_BYTES, 64 * 1024),
  logLevel: process.env.LOG_LEVEL ?? 'info',
  // Empty means the write endpoints are open. Set it from a Secret in a real
  // environment, never from the ConfigMap: config is not where secrets live.
  apiToken: process.env.API_TOKEN ?? '',
};
