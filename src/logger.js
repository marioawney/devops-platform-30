// One JSON object per line, so a log collector can parse it without a custom
// pattern. The format stays stable when this service moves into the cluster.
const levels = { debug: 10, info: 20, warn: 30, error: 40 };
const threshold = levels[process.env.LOG_LEVEL ?? 'info'] ?? levels.info;

function emit(level, event, fields = {}) {
  if (levels[level] < threshold) return;
  const line = { ts: new Date().toISOString(), level, event, ...fields };
  process.stdout.write(`${JSON.stringify(line)}\n`);
}

export const logger = {
  debug: (event, fields) => emit('debug', event, fields),
  info: (event, fields) => emit('info', event, fields),
  warn: (event, fields) => emit('warn', event, fields),
  error: (event, fields) => emit('error', event, fields),
};
