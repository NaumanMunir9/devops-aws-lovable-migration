'use strict';

/**
 * Cognito Post-Confirmation Trigger
 *
 * Fires after a user confirms their email.
 * Creates the user record in the application PostgreSQL database
 * so application code can join on user_id (Cognito sub) without
 * hitting Cognito APIs on every request.
 */

const { Pool } = require('pg');
const { SecretsManagerClient, GetSecretValueCommand } = require('@aws-sdk/client-secrets-manager');

let pool = null;

async function getPool() {
  if (pool) return pool;

  const sm = new SecretsManagerClient({ region: process.env.AWS_REGION });
  const { SecretString } = await sm.send(
    new GetSecretValueCommand({ SecretId: process.env.DB_SECRET_ARN })
  );
  const creds = JSON.parse(SecretString);

  pool = new Pool({
    host:     process.env.DB_PROXY_ENDPOINT,
    port:     5432,
    database: process.env.DB_NAME,
    user:     creds.username,
    password: creds.password,
    ssl:      { rejectUnauthorized: true },
    max:      2, // trigger fires rarely — keep pool small
    idleTimeoutMillis:    30000,
    connectionTimeoutMillis: 5000,
  });

  return pool;
}

exports.handler = async (event) => {
  // Safety: only act on PostConfirmation_ConfirmSignUp trigger
  if (event.triggerSource !== 'PostConfirmation_ConfirmSignUp') {
    return event;
  }

  const { sub, email, name } = event.request.userAttributes;

  try {
    const db = await getPool();

    // UPSERT — idempotent in case trigger fires more than once
    await db.query(
      `INSERT INTO users (id, email, display_name, created_at)
       VALUES ($1, $2, $3, NOW())
       ON CONFLICT (id) DO UPDATE
         SET email        = EXCLUDED.email,
             display_at   = NOW()
       `,
      [sub, email, name ?? email.split('@')[0]]
    );

    console.log(`User provisioned in app DB: ${sub} (${email})`);
  } catch (err) {
    // Log but do NOT throw — Cognito confirmation must succeed even if DB write fails.
    // A reconciliation job can back-fill missing users from Cognito user list.
    console.error('Failed to provision user in app DB:', sub, err);
  }

  // Cognito requires the event to be returned
  return event;
};
