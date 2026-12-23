import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { createServer } from 'node:http';
import { describe, it } from 'node:test';
import { createApp } from '../src/app.js';

// The manifests and the code drift apart silently: someone renames a health
// endpoint, the Deployment keeps probing the old path, and the pod restarts in
// a loop only once it is deployed. These tests read the probe paths out of the
// Deployment and ask the real service to answer them.
const deployment = readFileSync(new URL('../k8s/base/deployment.yaml', import.meta.url), 'utf8');

const probePaths = [...deployment.matchAll(/path:\s*(\/\S+)/g)].map((match) => match[1]);
const uniquePaths = [...new Set(probePaths)];

describe('kubernetes manifests', () => {
  it('probes the liveness and readiness endpoints by name', () => {
    assert.ok(uniquePaths.includes('/healthz'), 'the deployment must probe /healthz');
    assert.ok(uniquePaths.includes('/readyz'), 'the deployment must probe /readyz');
  });

  it('serves every path the probes call', async () => {
    const server = createServer(createApp());
    await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
    const baseUrl = `http://127.0.0.1:${server.address().port}`;
    try {
      for (const path of uniquePaths) {
        const response = await fetch(`${baseUrl}${path}`);
        assert.equal(response.status, 200, `${path} answered ${response.status}`);
      }
    } finally {
      await new Promise((resolve) => server.close(resolve));
    }
  });

  it('runs the container as a non-root user with no privilege escalation', () => {
    assert.match(deployment, /runAsNonRoot:\s*true/);
    assert.match(deployment, /allowPrivilegeEscalation:\s*false/);
    assert.match(deployment, /readOnlyRootFilesystem:\s*true/);
    assert.match(deployment, /drop:\s*\n\s*-\s*ALL/);
  });

  it('sets resource requests and limits', () => {
    assert.match(deployment, /requests:\s*\n\s*cpu:/);
    assert.match(deployment, /limits:\s*\n\s*cpu:/);
  });

  it('keeps the container port and the service target port in step', () => {
    const service = readFileSync(new URL('../k8s/base/service.yaml', import.meta.url), 'utf8');
    const containerPort = deployment.match(/containerPort:\s*(\d+)/)[1];
    const portName = deployment.match(/name:\s*http\n\s*containerPort/);
    assert.ok(portName, 'the container port must be named http so the service can target it');
    assert.equal(containerPort, '8080');
    assert.match(service, /targetPort:\s*http/);
    assert.match(service, /type:\s*ClusterIP/);
  });
});
