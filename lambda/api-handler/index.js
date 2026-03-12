'use strict';

/**
 * API Handler Lambda — replaces Supabase Edge Functions
 *
 * Routes:
 *   GET  /api/trades        list trade history for authenticated user
 *   GET  /api/account       return account summary + balance
 *   POST /api/orders        place a new order (forwarded to MT server)
 *   GET  /api/health        internal health check (no auth)
 */

const { Pool } = require('pg');
const { SecretsManagerClient, GetSecretValueCommand } = require('@aws-sdk/client-secrets-manager');

// ----------------------------------------------------------------
// DB connection pool — created outside the handler so it persists
// across warm Lambda invocations (avoids re-auth per request)
// ----------------------------------------------------------------

let pool = null;

async function getPool() {
  if (pool) return pool;

  const sm = new SecretsManagerClient({ region: process.env.AWS_REGION });
  const { SecretString } = await sm.send(
    new GetSecretValueCommand({ SecretId: process.env.DB_SECRET_ARN })
  );
  const creds = JSON.parse(SecretString);

  pool = new Pool({
    host:     process.env.DB_PROXY_ENDPOINT, // RDS Proxy — connection pooling handled there
    port:     5432,
    database: process.env.DB_NAME,
    user:     creds.username,
    password: creds.password,
    ssl:      { rejectUnauthorized: true },
    max:      5,    // low pool size — RDS Proxy multiplexes beyond this
    idleTimeoutMillis:    30000,
    connectionTimeoutMillis: 5000,
  });

  return pool;
}

// ----------------------------------------------------------------
// Helpers
// ----------------------------------------------------------------

function respond(statusCode, body) {
  return {
    statusCode,
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify(body),
  };
}

function getUserId(event) {
  // API Gateway HTTP API v2 JWT authorizer puts claims here
  return event.requestContext?.authorizer?.jwt?.claims?.sub ?? null;
}

// ----------------------------------------------------------------
// Route handlers
// ----------------------------------------------------------------

async function getTrades(event, db) {
  const userId = getUserId(event);
  if (!userId) return respond(401, { error: 'Unauthorized' });

  const params = event.queryStringParameters ?? {};
  const limit  = Math.min(parseInt(params.limit  ?? '50',  10), 500);
  const offset = Math.max(parseInt(params.offset ?? '0',   10), 0);

  const { rows } = await db.query(
    `SELECT id, symbol, direction, lots, open_price, close_price,
            open_time, close_time, profit, status
     FROM trades
     WHERE user_id = $1
     ORDER BY open_time DESC
     LIMIT $2 OFFSET $3`,
    [userId, limit, offset]
  );

  return respond(200, { trades: rows, limit, offset });
}

async function getAccount(event, db) {
  const userId = getUserId(event);
  if (!userId) return respond(401, { error: 'Unauthorized' });

  const { rows } = await db.query(
    `SELECT id, broker_account_id, balance, equity,
            margin, free_margin, status, last_sync_at
     FROM accounts
     WHERE user_id = $1
     LIMIT 1`,
    [userId]
  );

  if (!rows.length) return respond(404, { error: 'Account not found' });
  return respond(200, rows[0]);
}

async function postOrder(event, db) {
  const userId = getUserId(event);
  if (!userId) return respond(401, { error: 'Unauthorized' });

  let body;
  try {
    body = JSON.parse(event.body ?? '{}');
  } catch {
    return respond(400, { error: 'Invalid JSON body' });
  }

  const { symbol, direction, lots } = body;
  if (!symbol || !direction || !lots) {
    return respond(400, { error: 'symbol, direction, lots are required' });
  }
  if (!['BUY', 'SELL'].includes(direction.toUpperCase())) {
    return respond(400, { error: 'direction must be BUY or SELL' });
  }
  if (typeof lots !== 'number' || lots <= 0 || lots > 100) {
    return respond(400, { error: 'lots must be a positive number ≤ 100' });
  }

  const { rows } = await db.query(
    `INSERT INTO orders (user_id, symbol, direction, lots, status, created_at)
     VALUES ($1, $2, $3, $4, 'PENDING', NOW())
     RETURNING id, symbol, direction, lots, status, created_at`,
    [userId, symbol.toUpperCase(), direction.toUpperCase(), lots]
  );

  return respond(201, rows[0]);
}

// ----------------------------------------------------------------
// Main handler
// ----------------------------------------------------------------

exports.handler = async (event) => {
  const method     = event.requestContext?.http?.method ?? event.httpMethod;
  const rawPath    = event.rawPath ?? event.path ?? '/';
  const path       = rawPath.replace(/^\/api/, '');

  // Health check — no auth, no DB
  if (path === '/health' && method === 'GET') {
    return respond(200, { status: 'ok', ts: new Date().toISOString() });
  }

  let db;
  try {
    db = await getPool();
  } catch (err) {
    console.error('DB connection failed:', err);
    return respond(503, { error: 'Service unavailable' });
  }

  try {
    if (path === '/trades'  && method === 'GET')  return await getTrades(event, db);
    if (path === '/account' && method === 'GET')  return await getAccount(event, db);
    if (path === '/orders'  && method === 'POST') return await postOrder(event, db);

    return respond(404, { error: `Route ${method} ${rawPath} not found` });
  } catch (err) {
    console.error('Handler error:', err);
    return respond(500, { error: 'Internal server error' });
  }
};
