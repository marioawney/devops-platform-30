import { randomUUID } from 'node:crypto';
import { config } from './config.js';
import { logger } from './logger.js';
import { observeRequest, registry } from './metrics.js';
import { TaskStore, ValidationError } from './tasks.js';

const TASKS_PATH = '/api/v1/tasks';
const startedAt = Date.now();

function sendJson(res, status, body, headers = {}) {
  const payload = JSON.stringify(body);
  res.writeHead(status, {
    'content-type': 'application/json; charset=utf-8',
    'content-length': Buffer.byteLength(payload),
    'x-content-type-options': 'nosniff',
    ...headers,
  });
  res.end(payload);
}

function methodNotAllowed(res, allow) {
  return sendJson(res, 405, { error: { code: 'method_not_allowed' } }, { allow });
}

function readJsonBody(req, limitBytes) {
  return new Promise((resolve, reject) => {
    const chunks = [];
    let size = 0;
    req.on('data', (chunk) => {
      size += chunk.length;
      if (size > limitBytes) {
        reject(Object.assign(new Error('request body is too large'), { status: 413 }));
        req.destroy();
        return;
      }
      chunks.push(chunk);
    });
    req.on('end', () => {
      const raw = Buffer.concat(chunks).toString('utf8');
      if (raw.trim() === '') {
        resolve({});
        return;
      }
      try {
        resolve(JSON.parse(raw));
      } catch {
        reject(Object.assign(new Error('request body is not valid JSON'), { status: 400 }));
      }
    });
    req.on('error', reject);
  });
}

export function createApp({ store = new TaskStore(), apiToken = config.apiToken } = {}) {
  return async function handler(req, res) {
    const requestStarted = process.hrtime.bigint();
    const requestId = req.headers['x-request-id'] || randomUUID();
    res.setHeader('x-request-id', requestId);

    const url = new URL(req.url, 'http://localhost');
    const path = url.pathname.replace(/\/+$/, '') || '/';

    res.on('finish', () => {
      const durationSeconds = Number(process.hrtime.bigint() - requestStarted) / 1e9;
      const durationMs = durationSeconds * 1000;
      observeRequest({ method: req.method, path, status: res.statusCode, durationSeconds });
      logger.info('http.request', {
        requestId,
        method: req.method,
        path,
        status: res.statusCode,
        durationMs: Math.round(durationMs * 100) / 100,
      });
    });

    try {
      if (path === '/metrics') {
        if (req.method !== 'GET') return methodNotAllowed(res, 'GET');
        const body = await registry.metrics();
        res.writeHead(200, {
          'content-type': registry.contentType,
          'content-length': Buffer.byteLength(body),
        });
        return res.end(body);
      }

      if (path === '/healthz') {
        if (req.method !== 'GET') return methodNotAllowed(res, 'GET');
        return sendJson(res, 200, { status: 'ok' });
      }

      if (path === '/readyz') {
        if (req.method !== 'GET') return methodNotAllowed(res, 'GET');
        // Day 1 has no external dependency to check. Once the service owns a
        // database, this is where the connection check goes.
        return sendJson(res, 200, { status: 'ready', checks: {} });
      }

      if (path === '/api/v1/info') {
        if (req.method !== 'GET') return methodNotAllowed(res, 'GET');
        return sendJson(res, 200, {
          service: config.service,
          version: config.version,
          node: process.version,
          startedAt: new Date(startedAt).toISOString(),
          uptimeSeconds: Math.round((Date.now() - startedAt) / 1000),
        });
      }

      if (path === TASKS_PATH) {
        if (req.method === 'GET') {
          const items = store.list();
          return sendJson(res, 200, { count: items.length, items });
        }
        if (req.method === 'POST') {
          // Reads stay open, writes do not. With no token configured the
          // endpoint behaves as it did before this day, which is what keeps the
          // local development flow unchanged.
          if (apiToken && req.headers.authorization !== `Bearer ${apiToken}`) {
            return sendJson(res, 401, { error: { code: 'unauthorized' } }, { 'www-authenticate': 'Bearer' });
          }
          const body = await readJsonBody(req, config.maxBodyBytes);
          return sendJson(res, 201, store.create(body));
        }
        return methodNotAllowed(res, 'GET, POST');
      }

      if (path.startsWith(`${TASKS_PATH}/`)) {
        if (req.method !== 'GET') return methodNotAllowed(res, 'GET');
        const id = path.slice(TASKS_PATH.length + 1);
        const task = store.get(id);
        if (!task) {
          return sendJson(res, 404, { error: { code: 'not_found', message: `no task with id ${id}` } });
        }
        return sendJson(res, 200, task);
      }

      return sendJson(res, 404, {
        error: { code: 'not_found', message: `no route for ${req.method} ${path}` },
      });
    } catch (error) {
      if (error instanceof ValidationError) {
        return sendJson(res, 400, { error: { code: 'invalid_request', message: error.message } });
      }
      if (error?.status) {
        return sendJson(res, error.status, {
          error: {
            code: error.status === 413 ? 'payload_too_large' : 'invalid_request',
            message: error.message,
          },
        });
      }
      logger.error('http.request.failed', { requestId, message: error.message });
      return sendJson(res, 500, { error: { code: 'internal_error' } });
    }
  };
}
