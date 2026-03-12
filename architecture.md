# Architecture — AWS Lovable / Supabase Migration

## Diagram 1 — Full System Overview

```mermaid
flowchart LR
    subgraph Users["🌐 Internet"]
        U([👤 End Users])
        DEV([💻 Developers])
    end

    subgraph AWS_Edge["☁️ AWS Edge Layer"]
        R53[🌐 Route 53\nHosted Zone]
        CF[⚡ CloudFront\nDistribution + WAF]
        ACM[🔒 ACM\nWildcard SSL Cert]
    end

    subgraph AWS_App["🏗️ Application Layer — us-east-1"]
        S3_FE[🗂️ S3\nFrontend Bucket\nReact Build]
        APIGW[🌐 API Gateway\nHTTP API v2]
        LAM[λ Lambda\nNode.js 20]
        COG[🔐 Cognito\nUser Pool + App Client]
        SEC[🔒 Secrets Manager\nDB Credentials]
    end

    subgraph AWS_Data["🗄️ Data Layer — Private VPC"]
        PROXY[🔄 RDS Proxy]
        AURORA[(🐘 Aurora PostgreSQL\nServerless v2)]
        KMS[🔑 KMS CMK\nEncryption]
        S3_ART[🗂️ S3\nApp Storage\n+ Lambda Artifacts]
    end

    subgraph CICD_Block["⚙️ CI/CD"]
        GH[🐙 GitHub Actions\nOIDC — no static keys]
    end

    U --> R53 --> CF
    CF -->|Static assets| S3_FE
    CF -->|API requests\n/api/**| APIGW
    ACM --> CF
    APIGW -->|JWT Authorizer| COG
    APIGW --> LAM
    LAM --> PROXY --> AURORA
    LAM --> S3_ART
    SEC --> LAM
    AURORA --> KMS
    S3_ART --> KMS
    DEV --> GH
    GH -->|S3 sync\n+ CF invalidation| S3_FE
    GH -->|Lambda zip\ndeploy| LAM
```

---

## Diagram 2 — VPC and Network Topology

```mermaid
flowchart TB
    subgraph VPC["🏗️ VPC — 10.0.0.0/16"]
        subgraph PubA["Public Subnet A — 10.0.1.0/24"]
            NGW_A[🌐 NAT Gateway A]
            BAS[🔧 Bastion EC2\nmigration only\nterminated after use]
        end
        subgraph PubB["Public Subnet B — 10.0.2.0/24"]
            NGW_B[🌐 NAT Gateway B]
        end
        subgraph PrivA["Private Subnet A — 10.0.11.0/24"]
            LAM_ENI[λ Lambda ENI]
            PROXY_A[🔄 RDS Proxy\nEndpoint A]
        end
        subgraph PrivB["Private Subnet B — 10.0.12.0/24"]
            LAM_ENI_B[λ Lambda ENI]
            PROXY_B[🔄 RDS Proxy\nEndpoint B]
        end
        subgraph PrivC["Private Subnet C — 10.0.13.0/24\n(data — no Lambda)"]
            AU_W[(🐘 Aurora\nWriter)]
            AU_R[(🐘 Aurora\nReader)]
        end

        IGW[🌐 Internet\nGateway]
        SG_LAM[🔒 SG: Lambda\n443 egress only]
        SG_PROXY[🔒 SG: RDS Proxy\n5432 from Lambda SG]
        SG_AURORA[🔒 SG: Aurora\n5432 from Proxy SG]
    end

    IGW --> PubA & PubB
    PubA & PubB --> NGW_A & NGW_B
    PrivA & PrivB --> NGW_A & NGW_B
    PROXY_A & PROXY_B --> AU_W & AU_R
    LAM_ENI & LAM_ENI_B --> PROXY_A & PROXY_B
```

---

## Diagram 3 — Cognito Auth Flow (Supabase replacement)

```mermaid
sequenceDiagram
    autonumber
    actor U as 👤 User
    participant App as React App\n(Amplify SDK)
    participant COG as Cognito\nUser Pool
    participant APIGW as API Gateway\n(JWT Authorizer)
    participant LAM as Lambda
    participant DB as Aurora PostgreSQL

    Note over U,DB: Login Flow
    U->>App: Enter email + password
    App->>COG: InitiateAuth (USER_PASSWORD_AUTH)
    COG-->>App: IdToken + AccessToken + RefreshToken
    Note over App: Tokens stored in localStorage\n(same as Supabase session)

    Note over U,DB: Authenticated API Call
    U->>App: View trade data
    App->>APIGW: GET /api/trades\nAuthorization: Bearer <AccessToken>
    APIGW->>COG: Verify JWT signature\n(JWKS endpoint)
    COG-->>APIGW: Token valid + claims
    APIGW->>LAM: Invoke with authorizer context
    LAM->>DB: SELECT * FROM trades\nWHERE user_id = $1
    DB-->>LAM: Rows
    LAM-->>APIGW: 200 { trades: [...] }
    APIGW-->>App: Response
    App-->>U: Rendered trade list

    Note over U,DB: Token Refresh
    App->>COG: RefreshToken grant
    COG-->>App: New AccessToken (silently)
```

---

## Diagram 4 — Database Migration Flow

```mermaid
flowchart LR
    subgraph Source["📤 Source — Supabase"]
        SB[(🐘 Supabase\nPostgreSQL)]
        PGD[pg_dump\n--format=custom\n--jobs=4]
    end

    subgraph Transit["🔄 Migration Transit"]
        S3M[🗂️ S3\nmigration-dumps/\nSSE-KMS encrypted]
        BAS[🔧 Bastion EC2\nt3.small\nauto-terminated]
    end

    subgraph Target["📥 Target — AWS"]
        PGR[pg_restore\n--jobs=4\n--no-owner]
        AU[(🐘 Aurora\nPostgreSQL\nServerless v2)]
        VAL{🔍 Row Count\nValidation}
    end

    subgraph Cutover["🌐 DNS Cutover"]
        R53_OLD[Route 53\nold: supabase.co]
        R53_NEW[Route 53\nnew: CloudFront]
    end

    SB --> PGD --> S3M --> BAS --> PGR --> AU --> VAL
    VAL -->|✅ Pass| R53_NEW
    VAL -->|❌ Fail — rollback| R53_OLD
```

---

## Diagram 5 — Terraform Module Dependency Graph

```mermaid
flowchart TB
    KMS[🔑 kms\nCMK creation] --> NET

    subgraph NET["networking"]
        VPC[VPC + subnets]
        SG[Security Groups]
        NGW[NAT Gateways]
    end

    NET --> DB
    NET --> COMP
    KMS --> DB

    subgraph DB["database"]
        AURORA_MOD[Aurora Cluster\nServerless v2]
        PROXY_MOD[RDS Proxy]
        SEC_MOD[Secrets Manager\nDB password]
    end

    DB --> COMP

    subgraph COMP["compute"]
        LAMBDA_MOD[Lambda Functions\n+ IAM roles]
        APIGW_MOD[API Gateway\nHTTP API v2]
        COG_MOD[Cognito\nUser Pool]
    end

    COMP --> FE

    subgraph FE["frontend"]
        S3_MOD[S3 Buckets]
        CF_MOD[CloudFront\n+ WAF]
        R53_MOD[Route 53\nRecords]
        ACM_MOD[ACM Certificate]
    end
```
