# Traffic management and security

```mermaid
flowchart TB
    Dev[Local curl or browser] -->|port-forward 127.0.0.1 only| T[Service traefik ClusterIP]
    T --> TP[Traefik v3.8.1 Pod]
    TP -->|app.kubernetes.local /| API[Service api]
    TP -->|api.kubernetes.local /api /docs /openapi.json| API
    API --> P[FastAPI Pods]
    P -->|allowed by NetworkPolicy| PG[(PostgreSQL)]
    P -->|allowed by NetworkPolicy| R[(Redis)]
    Other[Any other Pod] -. blocked .-> PG
    Other -. blocked .-> R
    TLS[(Secret lab-tls, untracked key)] --> TP
```

## Controller choice and compatibility

The community ingress-nginx project is retired and its repository is archived, so it was not used. Traefik v3.8.1 (maintained, static manifests, no Helm) was chosen. **Official compatibility documentation did not state a Kubernetes version support matrix** for Traefik, and the same was true for the F5 NGINX and HAProxy controllers I checked (the F5 technical-specifications page could not be fetched). The cluster runs Kubernetes v1.37; compatibility was therefore verified by running the verification scripts, not by documentation. The controller uses only the stable `networking.k8s.io/v1` Ingress API.

`k8s/ingress/00-traefik.yaml` runs Traefik as non-root with a read-only root filesystem, all capabilities dropped, probes, resources, and RBAC limited to what the Ingress provider reads. Its Service is `ClusterIP`: nothing is exposed beyond the machine.

## Local access

```bash
./scripts/install-ingress.sh     # TLS Secret, Traefik, Ingress
./scripts/verify-ingress.sh      # loopback port-forward + curl checks
```

`verify-ingress.sh` uses `curl --resolve`/`Host:` headers, so `/etc/hosts` is not edited. HTTPS uses a self-signed 30-day certificate generated into `k8s/ingress/tls/` (git-ignored) and loaded as Secret `lab-tls`; curl verifies it with `--cacert`. `generate-tls.sh` validates existence, parseability, expiry (at least 24 h remaining, `TLS_MIN_VALID_SECONDS`), key/certificate match and covered hostnames before applying the Secret. Invalid material is never applied or overwritten silently; `--regenerate` backs it up first and `--validate-only` checks without touching the cluster.

| Request | Result |
| --- | --- |
| `app.kubernetes.local/`, `/health/ready`, `/api/database` | 200 |
| `api.kubernetes.local/api/...`, `/docs` | 200 |
| `api.kubernetes.local/`, `/health/ready` | 404 (path not routed) |
| unknown host | 404 |

## Secrets, DNS, RBAC and NetworkPolicy

`./scripts/verify-security.sh [secrets|dns|rbac|netpol|app-policies|all]` works in the disposable `security-demo` namespace and never prints values.

- **Secrets:** a Secret consumed by env var and read-only volume; rotation reaches the mounted file without a restart but the env var changes only after the Pod is recreated. `app-secrets` (PostgreSQL credentials) was untouched.
- **DNS:** Pods search `<ns>.svc.cluster.local svc.cluster.local cluster.local` with `ndots:5`; the headless `postgres` Service resolves to the Pod IP and `postgres-0.postgres...` gives a stable Pod name.
- **RBAC:** ServiceAccount `pod-reader` can get/list/watch Pods in its namespace only; `kubectl auth can-i --as` and real token requests confirm the denials. The in-cluster requests verify the API server against the CA certificate mounted with the ServiceAccount token (no `--no-check-certificate`).
- **NetworkPolicy:** kindnet's enforcement was proven first (allowed and denied clients in a demo namespace). Only then did `./scripts/install-security.sh` apply policies letting only API Pods reach PostgreSQL and Redis.

### NetworkPolicy trust boundary

The policies trust Pod **labels**: any Pod in `kubernetes-lab` labeled `app.kubernetes.io/name=api` can reach PostgreSQL and Redis. Anyone who can create or relabel Pods in that namespace can therefore bypass them, so Pod-create and label permissions are part of the boundary (RBAC must restrict them). Policies are namespaced selectors, not identity authentication.

Cleanup: `./scripts/cleanup-security.sh [--policies] [--ingress]`.

## Local-only limitations

Self-signed certificate; Kubernetes Secrets are only base64-encoded in etcd (no encryption at rest configured); no authentication on the application; the API is reachable from any Pod in the cluster because only the data tier is restricted; no egress policies; port-forward is not a production exposure mechanism; Traefik runs a single replica.
