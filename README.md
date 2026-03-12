# AWS Lovable / Supabase Migration — React SaaS to AWS

> Full infrastructure-as-code migration from Lovable Cloud (Supabase) to AWS: frontend on S3 + CloudFront, Cognito for auth, Aurora PostgreSQL Serverless v2 for the database, and Lambda + API Gateway replacing edge functions — with zero-downtime database migration scripts.

## Problem Statement

Teams that build on Lovable.dev or Supabase move fast initially, but hit a ceiling when they need stricter compliance requirements, custom networking rules, or more predictable cost scaling. The platform bundles auth, database, storage, and edge functions into a single managed layer — which is convenient until you need to separate concerns, apply WAF rules at the CDN edge, isolate your database inside a private VPC, or integrate with AWS services your business already runs.

Migrating away from a bundled BaaS is technically risky: auth tokens change issuer, database Row Level Security policies must be re-expressed as application-layer or IAM policy, and edge functions written in Deno need to be ported to Node.js Lambda with zero functional regression. Done badly, it creates a multi-week outage window. Done correctly with Terraform and a phased cut-over script, it's a same-weekend migration with rollback to the old stack available at any point.

## Solution Overview

This repo provisions the complete AWS target architecture via Terraform, provides a database migration script (`scripts/migrate-database.sh`) that performs a live `pg_dump` → S3 → `pg_restore` into Aurora, and ships GitHub Actions workflows for frontend CI/CD (build → S3 sync → CloudFront invalidation) and backend deploy (Lambda zip → API Gateway). The Cognito User Pool is configured to accept the same email/password combination so existing users migrate without a password-reset flow.

## Architecture

```mermaid
flowchart LR
    subgraph Internet["🌐 Internet"]
        U([👤 Users])
    end

    subgraph Edge["☁️ AWS Edge"]
        R53[🌐 Route 53\nDNS]
        CF[⚡ CloudFront\nDistribution]
        WAF[🔒 AWS WAF\nWeb ACL]
        ACM[🔒 ACM\nSSL Certificate]
    end

    subgraph Frontend["📦 Frontend — us-east-1"]
        S3[🗂️ S3 Bucket\nStatic Assets]
    end

    subgraph Auth["🔒 Auth"]
        COG[🔐 Cognito\nUser Pool]
        COG_ID[🔑 Cognito\nIdentity Pool]
    end

    subgraph API["⚙️ API Layer — us-east-1"]
        APIGW[🌐 API Gateway\nHTTP API v2]
        LAM_API[λ API Handler\nLambda]
        LAM_AUTH[λ Auth Trigger\nLambda]
        RDS_PROXY[🔄 RDS Proxy\nConnection Pool]
    end

    subgraph Data["🗄️ Data Layer — Private Subnets"]
        AURORA[(🐘 Aurora\nPostgreSQL\nServerless v2)]
        S3_DATA[🗂️ S3\nApp Storage]
        KMS[🔑 KMS\nEncryption Key]
    end

    subgraph CICD["⚙️ CI/CD"]
        GH[🐙 GitHub Actions]
        ECR_S3[🗂️ S3\nLambda Artifacts]
    end

    U --> R53
    R53 --> CF
    CF --> WAF
    CF --> S3
    WAF --> APIGW
    ACM --> CF
    APIGW --> LAM_API
    LAM_API --> RDS_PROXY
    LAM_AUTH --> COG
    RDS_PROXY --> AURORA
    AURORA --> KMS
    S3_DATA --> KMS
    GH --> S3
    GH --> ECR_S3
    GH --> APIGW
```

```mermaid
sequenceDiagram
    autonumber
    actor User
    participant CF as CloudFront
    participant S3 as S3 Static
    participant COG as Cognito
    participant APIGW as API Gateway
    participant LAM as Lambda
    participant DB as Aurora PostgreSQL

    User->>CF: GET / (HTTPS)
    CF->>S3: Origin fetch (cached)
    S3-->>CF: React app bundle
    CF-->>User: HTML + JS + CSS

    User->>COG: POST /oauth2/token (login)
    COG-->>User: JWT id_token + access_token

    User->>APIGW: GET /api/trades (Bearer JWT)
    APIGW->>APIGW: Cognito JWT Authorizer
    APIGW->>LAM: Invoke with event
    LAM->>DB: SELECT via RDS Proxy
    DB-->>LAM: ResultSet
    LAM-->>APIGW: 200 JSON
    APIGW-->>User: Trade data
```

```mermaid
flowchart TB
    subgraph Migration["🔄 Database Migration Flow"]
        SB[(Supabase\nPostgreSQL)]
        PGD[pg_dump\nlive export]
        S3M[🗂️ S3\nmigration-dumps/]
        PGR[pg_restore\nvia bastion]
        AU[(Aurora\nPostgreSQL)]
        VAL{✅ Row count\nvalidation}
        DNS_CUT[🌐 Route 53\nAPI DNS cutover]
    end

    SB --> PGD --> S3M --> PGR --> AU --> VAL
    VAL -->|Pass| DNS_CUT
    VAL -->|Fail| SB
```

## Tech Stack

| Layer | Technology |
|---|---|
| Frontend Hosting | Amazon S3 + CloudFront |
| DNS & SSL | Route 53 + ACM |
| Security | AWS WAF (CloudFront Web ACL) |
| Authentication | Amazon Cognito User Pool + Identity Pool |
| API | API Gateway HTTP API v2 |
| Compute | AWS Lambda (Node.js 20.x) |
| Database | Aurora PostgreSQL Serverless v2 (v15) |
| DB Networking | RDS Proxy (connection pooling) |
| Encryption | AWS KMS (CMK) |
| IaC | Terraform 1.7+ |
| CI/CD | GitHub Actions |
| Secrets | AWS Secrets Manager |

## Prerequisites

- [ ] AWS CLI configured: `aws configure` or `aws sso login`
- [ ] Terraform ≥ 1.7 installed (`brew install terraform`)
- [ ] Node.js ≥ 20 installed (`nvm install 20`)
- [ ] psql client installed (`brew install postgresql`)
- [ ] Existing Supabase Project URL + Service Role Key (for `pg_dump`)
- [ ] Domain registered in Route 53 (or CNAME delegation configured)
- [ ] Run `./scripts/prerequisites.sh` to validate all of the above

## Quick Start

```bash
# 1. Clone
git clone https://github.com/NaumanMunir9/devops-aws-lovable-migration
cd devops-aws-lovable-migration

# 2. Check prerequisites
chmod +x scripts/*.sh
./scripts/prerequisites.sh

# 3. Configure
cp terraform/terraform.tfvars.example terraform/terraform.tfvars
# Edit terraform.tfvars with your values

# 4. Deploy infrastructure
./scripts/deploy.sh

# 5. Migrate database
./scripts/migrate-database.sh

# 6. Deploy frontend
# Set VITE_API_URL and VITE_COGNITO_* env vars in your CI/CD (see Step 4)
git push origin main  # triggers GitHub Actions
```

## Detailed Deployment Steps

### Step 1 — Review and Edit Variables

```bash
cp terraform/terraform.tfvars.example terraform/terraform.tfvars
```

Open `terraform/terraform.tfvars` and fill in:

| Variable | Where to find it |
|---|---|
| `aws_region` | Your preferred region (us-east-1 recommended for ACM + CloudFront) |
| `domain_name` | Your registered domain (e.g. `app.mytradingplatform.com`) |
| `supabase_db_url` | Supabase project → Settings → Database → Connection string |
| `app_name` | Short slug, lowercase, no spaces |
| `environment` | `production` or `staging` |

### Step 2 — Deploy Core AWS Infrastructure

```bash
cd terraform
terraform init
terraform plan -out=tfplan
terraform apply tfplan
```

This creates (in order): KMS key → VPC + subnets + security groups → Aurora cluster + RDS Proxy → Cognito User Pool → S3 buckets → Lambda functions → API Gateway → CloudFront + WAF.

Estimated time: 15–20 minutes (Aurora cluster provisioning is the bottleneck).

### Step 3 — Migrate the Database

```bash
./scripts/migrate-database.sh
```

This script:
1. Runs `pg_dump` against your Supabase PostgreSQL connection string (custom format, parallel 4 jobs)
2. Uploads the dump to the migration S3 bucket
3. Connects to Aurora via a temporary EC2 bastion (provisioned + terminated automatically)
4. Runs `pg_restore` 
5. Validates row counts against Supabase source
6. Exits non-zero if validation fails (safe to re-run)

```bash
# To retry only restore (dump already in S3):
SKIP_DUMP=true ./scripts/migrate-database.sh
```

### Step 4 — Update Frontend Environment Variables

After Terraform apply, retrieve Cognito and API endpoints:

```bash
cd terraform
terraform output cognito_user_pool_id
terraform output cognito_client_id
terraform output api_gateway_endpoint
terraform output cloudfront_domain_name
```

Update your repo's GitHub Actions secrets (or `.env.production` for local testing):

```
VITE_AWS_REGION=us-east-1
VITE_COGNITO_USER_POOL_ID=<from above>
VITE_COGNITO_CLIENT_ID=<from above>
VITE_API_BASE_URL=<api_gateway_endpoint>
```

### Step 5 — Replace Supabase Client with AWS SDK

In your React app, replace:
```typescript
// BEFORE (Supabase)
import { createClient } from '@supabase/supabase-js'
const supabase = createClient(SUPABASE_URL, SUPABASE_ANON_KEY)
await supabase.auth.signInWithPassword({ email, password })
```

With:
```typescript
// AFTER (Cognito via Amplify)
import { signIn } from 'aws-amplify/auth';
await signIn({ username: email, password });
```

The Lambda functions in this repo map each Supabase RPC call to a REST endpoint — see `lambda/api-handler/routes/` for the mapping.

### Step 6 — DNS Cutover

Once you've verified the AWS stack works end-to-end in staging:

```bash
# This updates Route 53 to point your domain to CloudFront
# Run only after full validation
cd terraform
terraform apply -target=module.frontend.aws_route53_record.app
```

## Configuration Reference

| Variable | Description | Default | Required |
|---|---|---|---|
| `aws_region` | AWS deployment region | `us-east-1` | Yes |
| `app_name` | Application name slug | — | Yes |
| `environment` | `production` or `staging` | `production` | Yes |
| `domain_name` | Route 53 domain for the app | — | Yes |
| `supabase_db_url` | Supabase PostgreSQL connection string | — | Yes (migration only) |
| `aurora_min_capacity` | Aurora min ACUs (0.5 = scale-to-zero in staging) | `0.5` | No |
| `aurora_max_capacity` | Aurora max ACUs | `4` | No |
| `lambda_memory_mb` | API Lambda memory | `512` | No |
| `cognito_mfa_enabled` | Enable TOTP MFA | `false` | No |
| `waf_rate_limit` | WAF rate limit requests/5min per IP | `2000` | No |

## Architecture Decisions

- **Why S3 + CloudFront over Amplify Hosting:** CloudFront gives direct WAF integration and full cache control headers — both matter for a trading platform where stale UI data is a liability. Amplify abstracts this away.
- **Why Aurora Serverless v2 over RDS:** Aurora Serverless v2 scales ACUs in < 1 second (vs 5+ minutes for RDS storage autoscaling) and supports PostgreSQL 15 natively. Supabase runs PostgreSQL — Aurora guarantees wire compatibility for pg_dump/restore.
- **Why RDS Proxy over direct Lambda→Aurora:** Lambda is stateless and cold starts create connection storms. RDS Proxy pins connections (pgbouncer-equivalent) preventing `too many clients` errors at scale.
- **Why Cognito over self-hosted auth:** Supabase Auth is JWT-based. Cognito issues JWT access tokens with the same OIDC structure. Migrating means updating the jwt verifier endpoint — not restructuring auth logic throughout the app.
- **Why API Gateway HTTP API over REST API:** HTTP API has 70% lower cost, supports Lambda authorizers natively, and adds JWT authorizer built-in (just point it at Cognito).
- **Why KMS CMK over AWS-managed keys:** Trading/financial data requires audit evidence of key access. CMK enables CloudTrail key usage logs and key policy enforcement that AWS-managed keys don't expose.

## Cost Estimate (Approximate)

| Resource | Monthly Cost |
|---|---|
| CloudFront (10GB transfer/month) | ~$1 |
| S3 (static assets + migration bucket) | ~$2 |
| Cognito (up to 50K MAU) | Free |
| Aurora Serverless v2 (2 ACU avg, 20GB) | ~$70 |
| RDS Proxy | ~$15 |
| Lambda (1M requests) | ~$0.20 |
| API Gateway HTTP API (1M requests) | ~$1 |
| WAF (1M requests) | ~$6 |
| KMS (1 CMK + key requests) | ~$1 |
| Route 53 (1 hosted zone) | ~$0.50 |
| **Total** | **~$97/month** |

> Aurora is the dominant cost. Set `aurora_min_capacity = 0` in staging to scale to zero when idle.

## Cleanup

```bash
./scripts/teardown.sh

# Or manually:
cd terraform
terraform destroy
```

> **Warning:** `terraform destroy` deletes the Aurora cluster. Ensure you have a final `pg_dump` before running. Aurora has a 1-day deletion protection window by default (controlled by `deletion_protection` variable).

## Author

**Nauman Munir** — Senior DevOps & Cloud Engineer
- 🔗 [LinkedIn](https://www.linkedin.com/in/nauman-munir/)
- 💼 [Upwork](https://www.upwork.com/freelancers/~01bcb291153fc784dd?mp_source=share)
- 🐙 [GitHub](https://github.com/NaumanMunir9)

---
*Available for DevOps and Cloud Engineering engagements. Open to discussing your infrastructure challenges.*
