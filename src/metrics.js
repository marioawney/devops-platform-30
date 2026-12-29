import { collectDefaultMetrics, Counter, Histogram, Registry } from 'prom-client';

// One registry per process. The defaults cover CPU, memory, event loop lag and
// garbage collection, which is what answers "is the process healthy" rather
// than "is the service healthy".
export const registry = new Registry();
collectDefaultMetrics({ register: registry });

export const httpRequestsTotal = new Counter({
  name: 'http_requests_total',
  help: 'HTTP requests handled, by method, route and status code.',
  labelNames: ['method', 'route', 'status'],
  registers: [registry],
});

export const httpRequestDurationSeconds = new Histogram({
  name: 'http_request_duration_seconds',
  help: 'HTTP request duration in seconds, by method and route.',
  labelNames: ['method', 'route'],
  // Chosen around this service: a healthy request is milliseconds, a slow one
  // is hundreds of milliseconds. Buckets that never fill tell you nothing.
  buckets: [0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1, 2.5],
  registers: [registry],
});

// A route label has to be bounded or the metric explodes: one series per task
// id would grow with traffic and take Prometheus with it. Anything that is not
// one of the known paths collapses into one bucket instead.
export function routeLabel(path) {
  if (path === '/api/v1/tasks') return '/api/v1/tasks';
  if (path.startsWith('/api/v1/tasks/')) return '/api/v1/tasks/:id';
  if (path === '/' || path === '/healthz' || path === '/readyz' || path === '/metrics' || path === '/api/v1/info') {
    return path;
  }
  return 'unmatched';
}

export function observeRequest({ method, path, status, durationSeconds }) {
  const route = routeLabel(path);
  httpRequestsTotal.inc({ method, route, status: String(status) });
  httpRequestDurationSeconds.observe({ method, route }, durationSeconds);
}
