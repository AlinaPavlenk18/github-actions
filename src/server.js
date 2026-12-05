const http = require('http');
const { Pool } = require('pg');
const { isPalindrome } = require('./textUtils.js');
const { readSecret } = require('./config.js');
const Sentry = require('@sentry/node');

if (process.env.SENTRY_DSN) {
  Sentry.init({
    dsn: process.env.SENTRY_DSN,
    environment: process.env.SENTRY_ENVIRONMENT || 'production',
    release: process.env.APP_VERSION,
    tracesSampleRate: 0,
  });
}

const port = process.env.PORT || 3000;

let pool;
function getPool() {
  if (!pool) {
    pool = new Pool({
      host: process.env.PGHOST,
      port: Number(process.env.PGPORT || 5432),
      user: process.env.PGUSER,
      database: process.env.PGDATABASE,
      password: readSecret('PGPASSWORD'), 
      max: 2,
      connectionTimeoutMillis: 3000,
    });
  }
  return pool;
}

function sendJson(res, code, body) {
  res.writeHead(code, { 'Content-Type': 'application/json' });
  res.end(JSON.stringify(body));
}

function logRequest(req, res) {
  const t0 = process.hrtime.bigint();
  res.on('finish', () => {
    const ms = Number(process.hrtime.bigint() - t0) / 1e6;
    console.log(JSON.stringify({
      ts: new Date().toISOString(),
      level: res.statusCode >= 500 ? 'error' : 'info',
      msg: 'request',
      method: req.method,
      path: req.url.split('?')[0],
      status: res.statusCode,
      duration_ms: Math.round(ms * 10) / 10,
      color: process.env.COLOR || 'unknown',
    }));
  });
}

const server = http.createServer((req, res) => {
  if (req.url !== '/health') {
    logRequest(req, res);
  }

  if (req.url === '/debug/error') {
    const err = new Error('M16 test error: deliberate exception from /debug/error');
    Sentry.captureException(err);
    console.error(JSON.stringify({ ts: new Date().toISOString(), level: 'error', msg: err.message }));
    sendJson(res, 500, { status: 'error', error: 'test_error' });
    return;
  }

  if (req.url === '/health/db') {
    if (!process.env.PGHOST) {
      sendJson(res, 503, { status: 'error', error: 'db_not_configured' });
      return;
    }
    getPool()
      .query(`SELECT current_user AS db_user,
                     (SELECT count(*) FROM notes)::int AS notes,
                     COALESCE((SELECT ssl FROM pg_stat_ssl WHERE pid = pg_backend_pid()), false) AS tls,
                     (current_setting('rds.force_ssl', true) IS NOT NULL
                      OR EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'rds_superuser')) AS managed`)
      .then((r) => sendJson(res, 200, {
        status: 'ok',
        db_user: r.rows[0].db_user,
        notes: r.rows[0].notes,
        tls: r.rows[0].tls,
        managed: r.rows[0].managed,
        secret_version: process.env.DB_SECRET_VERSION || 'unknown',
      }))
      .catch((err) => sendJson(res, 503, { status: 'error', error: err.code || 'db_error' }));
    return;
  }

  sendJson(res, 200, {
    service: 'gha-ci-lab',
    version: process.env.APP_VERSION || 'unknown',
    isPalindromeCheck: isPalindrome('racecar'),
  });
});

server.listen(port, () => {
  console.log(`Server listening on port ${port}`);
});