import assert from 'node:assert/strict';
import { createServer } from 'node:http';
import { describe, it } from 'node:test';
import { createApp } from '../src/app.js';

// Every test gets its own server and its own store, so nothing leaks between
// cases. The kernel picks the port.
async function withServer(run) {
  const server = createServer(createApp());
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  const baseUrl = `http://127.0.0.1:${server.address().port}`;
  try {
    await run(baseUrl);
  } finally {
    await new Promise((resolve) => server.close(resolve));
  }
}

const postTask = (baseUrl, body) =>
  fetch(`${baseUrl}/api/v1/tasks`, {
    method: 'POST',
    headers: { 'content-type': 'application/json' },
    body: typeof body === 'string' ? body : JSON.stringify(body),
  });

async function withTokenServer(run) {
  const server = createServer(createApp({ apiToken: 'drill-token' }));
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  const baseUrl = `http://127.0.0.1:${server.address().port}`;
  try {
    await run(baseUrl);
  } finally {
    await new Promise((resolve) => server.close(resolve));
  }
}

describe('health endpoints', () => {
  it('answers liveness without touching any dependency', async () => {
    await withServer(async (baseUrl) => {
      const response = await fetch(`${baseUrl}/healthz`);
      assert.equal(response.status, 200);
      assert.deepEqual(await response.json(), { status: 'ok' });
    });
  });

  it('answers readiness', async () => {
    await withServer(async (baseUrl) => {
      const response = await fetch(`${baseUrl}/readyz`);
      assert.equal(response.status, 200);
      assert.equal((await response.json()).status, 'ready');
    });
  });

  it('rejects a wrong method on liveness with 405 and an allow header', async () => {
    await withServer(async (baseUrl) => {
      const response = await fetch(`${baseUrl}/healthz`, { method: 'DELETE' });
      assert.equal(response.status, 405);
      assert.equal(response.headers.get('allow'), 'GET');
    });
  });
});

describe('service info', () => {
  it('reports the service name, version and uptime', async () => {
    await withServer(async (baseUrl) => {
      const response = await fetch(`${baseUrl}/api/v1/info`);
      assert.equal(response.status, 200);
      const body = await response.json();
      assert.equal(body.service, 'devops-platform-30');
      assert.match(body.version, /^\d+\.\d+\.\d+$/);
      assert.match(body.node, /^v\d+\./);
      assert.equal(typeof body.uptimeSeconds, 'number');
    });
  });
});

describe('tasks api', () => {
  it('starts empty', async () => {
    await withServer(async (baseUrl) => {
      const response = await fetch(`${baseUrl}/api/v1/tasks`);
      assert.equal(response.status, 200);
      assert.deepEqual(await response.json(), { count: 0, items: [] });
    });
  });

  it('creates a task and returns it from the list and by id', async () => {
    await withServer(async (baseUrl) => {
      const created = await postTask(baseUrl, { title: 'Write the runbook' });
      assert.equal(created.status, 201);
      const task = await created.json();
      assert.match(task.id, /^[0-9a-f-]{36}$/);
      assert.equal(task.title, 'Write the runbook');
      assert.equal(task.status, 'open');

      const list = await (await fetch(`${baseUrl}/api/v1/tasks`)).json();
      assert.equal(list.count, 1);
      assert.equal(list.items[0].id, task.id);

      const single = await fetch(`${baseUrl}/api/v1/tasks/${task.id}`);
      assert.equal(single.status, 200);
      assert.equal((await single.json()).title, 'Write the runbook');
    });
  });

  it('rejects a task without a title', async () => {
    await withServer(async (baseUrl) => {
      const response = await postTask(baseUrl, { status: 'open' });
      assert.equal(response.status, 400);
      assert.equal((await response.json()).error.code, 'invalid_request');
    });
  });

  it('rejects an unknown status', async () => {
    await withServer(async (baseUrl) => {
      const response = await postTask(baseUrl, { title: 'Ship it', status: 'later' });
      assert.equal(response.status, 400);
    });
  });

  it('rejects a body that is not JSON', async () => {
    await withServer(async (baseUrl) => {
      const response = await postTask(baseUrl, 'title=broken');
      assert.equal(response.status, 400);
    });
  });

  it('returns 404 for an unknown task', async () => {
    await withServer(async (baseUrl) => {
      const response = await fetch(`${baseUrl}/api/v1/tasks/does-not-exist`);
      assert.equal(response.status, 404);
      assert.equal((await response.json()).error.code, 'not_found');
    });
  });

  it('returns 404 for an unknown route', async () => {
    await withServer(async (baseUrl) => {
      const response = await fetch(`${baseUrl}/nope`);
      assert.equal(response.status, 404);
    });
  });

  it('keeps a client supplied request id and mints one otherwise', async () => {
    await withServer(async (baseUrl) => {
      const supplied = await fetch(`${baseUrl}/healthz`, { headers: { 'x-request-id': 'req-123' } });
      assert.equal(supplied.headers.get('x-request-id'), 'req-123');

      const minted = await fetch(`${baseUrl}/healthz`);
      assert.match(minted.headers.get('x-request-id'), /^[0-9a-f-]{36}$/);
    });
  });
});

describe('write token', () => {
  it('refuses a write without the token but still answers reads', async () => {
    await withTokenServer(async (baseUrl) => {
      const write = await postTask(baseUrl, { title: 'no token' });
      assert.equal(write.status, 401);
      assert.equal((await write.json()).error.code, 'unauthorized');
      assert.equal(write.headers.get('www-authenticate'), 'Bearer');

      const read = await fetch(`${baseUrl}/api/v1/tasks`);
      assert.equal(read.status, 200);
      assert.equal((await read.json()).count, 0);
    });
  });

  it('accepts a write that carries the token', async () => {
    await withTokenServer(async (baseUrl) => {
      const response = await fetch(`${baseUrl}/api/v1/tasks`, {
        method: 'POST',
        headers: { 'content-type': 'application/json', authorization: 'Bearer drill-token' },
        body: JSON.stringify({ title: 'with token' }),
      });
      assert.equal(response.status, 201);
      assert.equal((await response.json()).title, 'with token');
    });
  });
});

describe('metrics', () => {
  it('exposes Prometheus text format', async () => {
    await withServer(async (baseUrl) => {
      const response = await fetch(`${baseUrl}/metrics`);
      assert.equal(response.status, 200);
      assert.match(response.headers.get('content-type'), /text\/plain/);
      const body = await response.text();
      assert.match(body, /# TYPE http_requests_total counter/);
      assert.match(body, /http_request_duration_seconds_bucket/);
      assert.match(body, /nodejs_eventloop_lag_seconds|process_cpu_seconds_total/);
    });
  });

  it('counts a request by method, route and status', async () => {
    await withServer(async (baseUrl) => {
      const created = await postTask(baseUrl, { title: 'counted' });
      assert.equal(created.status, 201);
      const body = await (await fetch(`${baseUrl}/metrics`)).text();
      assert.match(
        body,
        /http_requests_total\{method="POST",route="\/api\/v1\/tasks",status="201"\} \d+/,
      );
    });
  });

  it('keeps the route label bounded for unknown paths', async () => {
    await withServer(async (baseUrl) => {
      const missing = await fetch(`${baseUrl}/api/v1/tasks/some-random-id/extra`);
      assert.equal(missing.status, 404);
      const body = await (await fetch(`${baseUrl}/metrics`)).text();
      assert.match(body, /route="unmatched"/);
      assert.doesNotMatch(body, /some-random-id/);
    });
  });
});
