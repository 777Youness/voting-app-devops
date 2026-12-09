# voting-app-devops

[![CI/CD](https://github.com/777Youness/voting-app-devops/actions/workflows/ci.yml/badge.svg)](https://github.com/777Youness/voting-app-devops/actions/workflows/ci.yml)

End-to-end DevOps project: a 5-service microservices application packaged with **Docker**, orchestrated with **Kubernetes**, deployed on **AWS** with **Terraform**, and shipped automatically by a **GitHub Actions CI/CD pipeline** that uses **OIDC** and **AWS Systems Manager**, with no stored credentials and no inbound deployment port.

> **Scope:** the application code (`vote/`, `result/`, `worker/`) comes from Docker's open-source [Example Voting App](https://github.com/dockersamples/example-voting-app). This repository adds everything around it: Kubernetes manifests, CI/CD pipeline, AWS infrastructure as code, security hardening and operations documentation.

---

## Architecture

### Delivery pipeline and AWS infrastructure

```mermaid
flowchart LR
    dev["Developer<br/>git push"] --> repo["GitHub repository"]
    repo --> build["GitHub Actions<br/>build x3 (matrix)"]
    build -->|"push image:sha-xxxxxxx"| ghcr[("GHCR<br/>container registry")]
    build --> deploy["GitHub Actions<br/>deploy job"]
    deploy -->|"OIDC token"| sts["AWS STS<br/>temporary role"]
    deploy -->|"ssm:SendCommand"| ssm["AWS Systems Manager"]

    subgraph aws["AWS eu-west-3 · VPC 10.0.0.0/16 · public subnet 10.0.1.0/24"]
        subgraph ec2["EC2 t3.small · Ubuntu 24.04 · k3s"]
            k8s["Kubernetes namespace<br/>voting-app"]
        end
    end

    ssm -->|"kubectl set image<br/>rolling update"| k8s
    k8s -->|"pull images"| ghcr
```

### Application

```mermaid
flowchart LR
    user(("User")) -->|":31000"| vote["vote<br/>Python / Flask"]
    user -->|":31001"| result["result<br/>Node.js"]
    vote -->|"push vote"| redis[("Redis<br/>queue")]
    redis -->|"pop vote"| worker["worker<br/>.NET"]
    worker -->|"store"| db[("PostgreSQL<br/>persistent volume")]
    db -->|"read totals"| result
```

| Service | Technology | Role | Exposure |
|---|---|---|---|
| `vote` | Python / Flask | Voting web page | NodePort 31000 |
| `result` | Node.js / Socket.io | Live results page | NodePort 31001 |
| `worker` | .NET | Moves votes from Redis to PostgreSQL | Internal only |
| `redis` | Redis (official image) | In-memory queue | Internal only (ClusterIP) |
| `db` | PostgreSQL 15 (official image) | Persistent storage | Internal only (ClusterIP) |

---

## Tech stack

| Area | Tools |
|---|---|
| Containers | Docker, multi-stage builds, Docker Compose |
| Orchestration | Kubernetes (Docker Desktop locally, k3s on AWS) |
| CI | GitHub Actions (matrix build, Buildx, layer cache), GHCR |
| CD | GitHub Actions + GitHub OIDC + AWS STS + AWS Systems Manager Run Command |
| Infrastructure as Code | Terraform (AWS provider v6) |
| AWS | VPC, subnet, Internet Gateway, route table, security group, EC2, IAM roles and instance profile, OIDC provider, SSM, Budgets |

---

## Repository structure

```
.
├── .github/workflows/ci.yml   # CI (build + push to GHCR) and CD (deploy via OIDC + SSM)
├── infra/                     # Terraform: network, firewall, IAM/OIDC, EC2 + k3s bootstrap
│   ├── main.tf
│   ├── iam.tf
│   ├── variables.tf
│   ├── outputs.tf
│   └── user_data.sh           # First-boot script: installs k3s and deploys the app
├── k8s/voting-app.yaml        # Hardened Kubernetes manifests
├── vote/  result/  worker/    # Application services (upstream)
├── healthchecks/  seed-data/  # Upstream helpers
└── docker-compose.yml         # Local development stack
```

---

## How it works

### 1. Continuous Integration
On every push to `main` (and as a build-only check on pull requests), a **matrix job** builds the `vote`, `result` and `worker` images in parallel and pushes them to GHCR with two tags:
- `sha-<commit>`: immutable and traceable. The cluster always runs a known commit, which makes rollbacks straightforward.
- `latest`: convenience tag for the default branch.

Registry login uses the short-lived `GITHUB_TOKEN`, with `packages: write` as the only extra permission.

### 2. Continuous Deployment
After a successful build on `main`, the `deploy` job:
1. Requests an **OIDC token** from GitHub and exchanges it for **temporary AWS credentials** (1-hour session) through `sts:AssumeRoleWithWebIdentity`. No AWS keys are stored in GitHub.
2. Finds the running server **by its `Project` tag** (its IP changes every time the infrastructure is recreated). If no server is running, the deploy is skipped instead of failing.
3. Uses **SSM Run Command** to run `kubectl set image ... :sha-<commit>` on the server, then waits for `kubectl rollout status`. This gives a **zero-downtime rolling update**.

The SSM agent on the instance connects *outbound* to AWS, so **no inbound port is opened for deployments**.

### 3. Infrastructure
`terraform apply` creates the VPC, public subnet, Internet Gateway, route table, security group, IAM roles and EC2 instance. On first boot, `user_data.sh` installs **k3s** and deploys the application directly from this repository, so a fresh environment is fully running about 5 minutes after `apply`.

---

## Security choices

| Choice | Why |
|---|---|
| **GitHub OIDC instead of access keys** | No long-lived AWS credentials exist anywhere in the pipeline |
| **Trust policy pinned to the repo's immutable IDs** (`repo:owner@id/repo@id:ref:refs/heads/main`) | Only this repository's `main` branch can assume the deploy role, even if a repository with the same name is created later |
| **Least-privilege deploy role** | It can only find instances, send `AWS-RunShellScript` to instances tagged `Project=voting-app-devops`, and read command results |
| **SSM instead of SSH for deployments** | No SSH port opened to the internet, no private key stored in CI |
| **Security group limited to one IP (`/32`)** | SSH and the app NodePorts are reachable only from the operator's address |
| **IMDSv2 required** | Mitigates SSRF attacks that target the EC2 metadata service |
| **Database credentials in a Kubernetes Secret** | Created out-of-band (`kubectl create secret`), never committed to Git |
| **Terraform state and variables git-ignored** | `*.tfstate` and `*.tfvars` can contain sensitive data |
| **Local `aws login` instead of IAM access keys** | Short-lived, automatically refreshed credentials on the workstation; root user locked with MFA |

---

## Kubernetes hardening (compared with the upstream manifests)

| Improvement | Purpose |
|---|---|
| Dedicated namespace `voting-app` | Isolation and easy cleanup |
| Images from this project's own CI (GHCR) | The cluster runs what this pipeline built |
| Secret for PostgreSQL credentials | No plain-text password in manifests |
| PersistentVolumeClaim for PostgreSQL | Votes survive pod restarts (upstream used `emptyDir`) |
| `strategy: Recreate` for the database | A ReadWriteOnce volume can only be attached to one pod at a time |
| `startupProbe` | Gives slow-starting containers up to 150 s before liveness checks begin |
| `readinessProbe` / `livenessProbe` | Traffic only reaches ready pods; hung containers are restarted |
| CPU and memory requests and limits | Predictable scheduling on a 2 GB node; one service cannot starve the others |

---

## Run it

### Locally with Docker Compose
```bash
docker compose up --build -d
docker compose ps
```
Vote: http://localhost:8080 · Results: http://localhost:8081

### Locally on Kubernetes (Docker Desktop)
```bash
kubectl create namespace voting-app
kubectl create secret generic db-credentials -n voting-app \
  --from-literal=POSTGRES_USER=postgres --from-literal=POSTGRES_PASSWORD=postgres
kubectl apply -f k8s/voting-app.yaml
kubectl get pods -n voting-app
```
Vote: http://localhost:31000 · Results: http://localhost:31001

### On AWS

**Prerequisites:** Terraform ≥ 1.6, AWS CLI v2 (≥ 2.32, for `aws login`), and an SSH key at `~/.ssh/voting-app`.

1. Sign in, and create a profile that lets Terraform fetch fresh short-lived credentials (one-time setup):
   ```ini
   # ~/.aws/config
   [profile terraform]
   credential_process = aws configure export-credentials --profile default --format process
   region = eu-west-3
   ```
   ```bash
   aws login
   export AWS_PROFILE=terraform        # PowerShell: $env:AWS_PROFILE = "terraform"
   ```
2. Provide your public IP and deploy:
   ```bash
   cd infra
   echo 'my_ip = "203.0.113.10/32"' > terraform.tfvars   # replace with your IP
   terraform init
   terraform apply
   ```
3. Configure CD once: add the `github_deploy_role_arn` output as the repository secret `AWS_DEPLOY_ROLE_ARN`.
4. Open the `vote_url` and `result_url` outputs (allow about 5 minutes for k3s and the app to start).
5. **Always destroy when done:**
   ```bash
   terraform destroy
   ```

> **Forks:** the OIDC trust policy in `infra/iam.tf` is pinned to this repository's immutable IDs. Replace the `sub` value with your own (you can read it from the token claims in a workflow run).

---

## Cost policy

- No EKS (it charges for its control plane). A single **k3s** node on a free-plan-eligible `t3.small` instead.
- NodePort services instead of a cloud load balancer.
- **`terraform destroy` after every session**: the whole environment is recreated from code in minutes.
- An **AWS Budgets** alert on the account.

---

## Troubleshooting log (real incidents)

### 1. Every Docker build failed at once with `input/output error`
- **Symptom:** all three builds failed at the same step. The next attempts failed with `libstdc++.so.6: file too short`, even after pruning.
- **Diagnosis:** because every service failed simultaneously, the Dockerfiles were ruled out. A minimal test (`docker run --rm python:3.11-slim apt-get --version`) reproduced the error in the base image alone: a corrupted layer in Docker's local image store, reused from cache on every pull.
- **Fix:** switched Docker Desktop to a fresh image store and re-pulled.
- **Lesson:** isolate the failure with the smallest possible test before changing anything.

### 2. `result` pod stuck in a restart loop
- **Symptom:** `RESTARTS: 5`. Events showed `Liveness probe failed: connection refused`, and the container was terminated with **exit code 143** (SIGTERM).
- **Diagnosis:** the container was healthy, just slow to start under a tight CPU limit (250m). The liveness probe killed it before Node.js began listening.
- **Fix:** added a `startupProbe` (liveness only starts once the app is up) and raised the CPU limit to 500m. Restarts dropped to 0.
- **Lesson:** liveness probes must not cover the startup phase; exit code 143 means *killed*, not *crashed*.

### 3. CD failed with `Not authorized to perform sts:AssumeRoleWithWebIdentity`
- **Symptom:** the deploy job could not assume the AWS role.
- **Diagnosis:** decoded the OIDC token claims inside the pipeline. GitHub's `sub` claim contained immutable owner and repository IDs (`repo:777Youness@<id>/voting-app-devops@<id>:...`), so the `StringEquals` condition never matched.
- **Fix:** pinned the trust policy to the exact `sub` value.
- **Lesson:** debug IAM trust issues by reading the real token claims instead of guessing. Pinning to immutable IDs also protects against repository-name reuse.

### 4. Terraform `ExpiredToken` after a short time
- **Cause:** short-lived credentials had been exported as environment variables (a snapshot that never refreshes). Environment variables also take precedence over profiles in the AWS credential chain.
- **Fix:** a `credential_process` profile, so Terraform asks the CLI for fresh credentials each time.

---

## Roadmap

- [x] Containerised stack running with Docker Compose
- [x] Kubernetes deployment with hardened manifests
- [x] CI: matrix build, commit-SHA tags, GHCR
- [x] Terraform: VPC, security group, IAM, EC2 bootstrapping k3s
- [x] CD: GitHub OIDC + SSM rolling updates
- [ ] Failure drills documented: `CrashLoopBackOff`, wrong Service port, `ImagePullBackOff`
- [ ] Monitoring with Prometheus and Grafana
- [ ] Remote Terraform state in S3 with locking
- [ ] GitOps (Argo CD) so that manifest changes, not only image updates, are deployed automatically

## Known limitations

- The upstream application code hardcodes the PostgreSQL credentials, so the Secret must keep the default values until the apps read them from environment variables.
- Single-node cluster: no high availability.
- HTTP only, on NodePorts (no ingress or TLS).
- The CD job updates image tags; changes to `k8s/voting-app.yaml` itself are applied on fresh infrastructure (via `user_data.sh`), not on a running cluster.

---

## Credits

Application code: [dockersamples/example-voting-app](https://github.com/dockersamples/example-voting-app) by Docker, Inc. and contributors, distributed under the license in [`LICENSE`](LICENSE).
Kubernetes hardening, CI/CD, infrastructure as code and documentation: [Youness EL FAQUIR](https://github.com/777Youness).
