import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { describe, it } from 'node:test';

// The dashboard is a file in this repository, so it gets the same treatment as
// code: parsed, and checked against what the service actually exports. A panel
// with a typo in the metric name is a blank graph that nobody notices until an
// incident.
const dashboard = JSON.parse(
  readFileSync(new URL('../monitoring/grafana/dashboards/task-service.json', import.meta.url), 'utf8'),
);

const exportedMetrics = [
  'http_requests_total',
  'http_request_duration_seconds_bucket',
  'up',
];

describe('grafana dashboard', () => {
  it('has a stable uid, a title and panels', () => {
    assert.equal(dashboard.uid, 'task-service-red');
    assert.equal(typeof dashboard.title, 'string');
    assert.ok(dashboard.title.length > 0);
    assert.ok(Array.isArray(dashboard.panels));
    assert.ok(dashboard.panels.length >= 5, 'expected at least five panels');
  });

  it('queries only metrics the service exports', () => {
    for (const panel of dashboard.panels) {
      for (const target of panel.targets ?? []) {
        assert.ok(
          exportedMetrics.some((metric) => target.expr.includes(metric)),
          `panel "${panel.title}" queries something the service does not export: ${target.expr}`,
        );
      }
    }
  });

  it('takes its datasource from the dashboard variable', () => {
    assert.equal(dashboard.templating.list[0].name, 'datasource');
    for (const panel of dashboard.panels) {
      assert.equal(panel.datasource.uid, '${datasource}', `panel "${panel.title}" pins a datasource`);
      for (const target of panel.targets ?? []) {
        assert.equal(target.datasource.uid, '${datasource}');
      }
    }
  });
});
