// A webhook receiver for Alertmanager. It exists so the alerting path can be
// checked end to end: an alert that fires in Prometheus has to reach a process
// that is not Prometheus before anyone can claim alerting works.
//
// It is deliberately small: POST /alerts appends what Alertmanager sent,
// GET /alerts reads it back, and the last 50 batches are kept in memory.
import { createServer } from 'node:http';

const MAX_BATCHES = 50;
const MAX_BODY_BYTES = 256 * 1024;

function sendJson(res, status, body) {
  const payload = JSON.stringify(body);
  res.writeHead(status, {
    'content-type': 'application/json; charset=utf-8',
    'content-length': Buffer.byteLength(payload),
  });
  res.end(payload);
}

function readBody(req) {
  return new Promise((resolve, reject) => {
    const chunks = [];
    let size = 0;
    req.on('data', (chunk) => {
      size += chunk.length;
      if (size > MAX_BODY_BYTES) {
        reject(Object.assign(new Error('body too large'), { status: 413 }));
        req.destroy();
        return;
      }
      chunks.push(chunk);
    });
    req.on('end', () => resolve(Buffer.concat(chunks).toString('utf8')));
    req.on('error', reject);
  });
}

export function createSink() {
  const batches = [];

  return async function handler(req, res) {
    const url = new URL(req.url, 'http://localhost');
    const path = url.pathname.replace(/\/+$/, '') || '/';

    if (path === '/healthz' || path === '/readyz') {
      return sendJson(res, 200, { status: 'ok' });
    }

    if (path === '/alerts') {
      if (req.method === 'GET') {
        const items = batches.flatMap((batch) => batch.alerts);
        return sendJson(res, 200, { count: items.length, items });
      }
      if (req.method === 'POST') {
        let payload;
        try {
          payload = JSON.parse(await readBody(req));
        } catch (error) {
          return sendJson(res, error.status ?? 400, { error: { code: 'bad_request' } });
        }
        const alerts = Array.isArray(payload?.alerts) ? payload.alerts : [];
        if (alerts.length === 0) {
          return sendJson(res, 400, { error: { code: 'no_alerts' } });
        }
        batches.push({ receivedAt: new Date().toISOString(), alerts });
        while (batches.length > MAX_BATCHES) batches.shift();
        return sendJson(res, 200, { received: alerts.length });
      }
      return sendJson(res, 405, { error: { code: 'method_not_allowed' } });
    }

    return sendJson(res, 404, { error: { code: 'not_found' } });
  };
}

const isMain = process.argv[1] && process.argv[1].endsWith('alert-sink.js');
if (isMain) {
  const port = Number.parseInt(process.env.PORT ?? '8080', 10);
  createServer(createSink()).listen(port, '0.0.0.0', () => {
    process.stdout.write(JSON.stringify({ level: 'info', msg: 'alert sink listening', port }) + '\n');
  });
}
