# Implementation roadmap

Each phase is implemented, verified, documented, committed, and pushed independently.

1. **Project foundation** — repository, lightweight application, tests, containers, and baseline documentation.
2. **Local Kubernetes tooling** — Docker Desktop, kubectl, kind, Helm, and compatibility verification.
3. **Local cluster** — create and inspect a resource-conscious kind cluster.
4. **Core workloads** — Pods, Deployments, Services, and ConfigMaps.
5. **Application deployment** — deploy FastAPI, PostgreSQL, and Redis.
6. **Health management** — startup, readiness, and liveness probes.
7. **Resources and scaling** — requests, limits, Metrics Server, and HPA.
8. **Traffic and configuration** — Ingress, Secrets, and internal DNS.
9. **Release operations** — rolling updates, failed deployments, and rollbacks.
10. **Helm packaging** — reusable, validated application chart.
11. **CI/CD** — tests and an ephemeral kind deployment in GitHub Actions.
12. **Failure practice** — reproduce and diagnose common Kubernetes failures.
13. **Final review** — integration tests, security review, and documentation audit.
