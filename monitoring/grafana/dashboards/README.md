# Dashboards

Every `*.json` file here is provisioned into Grafana automatically. The kustomize
overlay turns this directory into a ConfigMap that Grafana mounts at startup, so
adding a dashboard is a pull request and not a click.

Two rules keep that honest:

- The file is the source of truth. Grafana is configured with `allowUiUpdates:
  false`, so a change made in the UI is gone on the next restart. Make the change
  here instead.
- A panel that queries a metric the service does not export renders as an empty
  graph and never complains. `test/dashboard.test.js` checks every query against
  the metrics in `src/metrics.js`, and `monitoring-drill.sh` reads the dashboard
  back out of a running Grafana.
