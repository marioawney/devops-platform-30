import { createServer } from 'node:http';
import { createApp } from './app.js';
import { config } from './config.js';
import { logger } from './logger.js';

const server = createServer(createApp());

server.listen(config.port, config.host, () => {
  logger.info('server.started', {
    service: config.service,
    version: config.version,
    host: config.host,
    port: config.port,
  });
});

let shuttingDown = false;

function shutdown(signal) {
  if (shuttingDown) return;
  shuttingDown = true;
  logger.info('server.shutdown.started', { signal });

  const forceExit = setTimeout(() => {
    logger.error('server.shutdown.timeout', { signal });
    process.exit(1);
  }, config.shutdownTimeoutMs);
  forceExit.unref();

  server.close((error) => {
    if (error) {
      logger.error('server.shutdown.failed', { message: error.message });
      process.exit(1);
    }
    logger.info('server.stopped', {});
    process.exit(0);
  });
}

process.on('SIGTERM', () => shutdown('SIGTERM'));
process.on('SIGINT', () => shutdown('SIGINT'));
