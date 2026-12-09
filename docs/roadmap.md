# Implementation roadmap

Each phase is implemented, verified, documented, committed, and pushed independently.

1. **Project foundation — complete** — repository, lightweight application, tests, containers, and baseline documentation.
2. **Local tooling and cluster — complete** — compatible Docker, kubectl, kind, and Helm tooling; one control-plane and two worker nodes; DNS and connectivity verification.
3. **Core workload practice — complete** — inspect Pods, Deployments, Services, and ConfigMaps; practice scaling, scheduling, self-healing, DNS, and debugging commands.
4. **Application deployment — complete** — deploy FastAPI, PostgreSQL, and Redis; verify DNS, storage persistence, EndpointSlices, and application connectivity.
5. **Health management — complete** — startup, readiness, and liveness probes.
6. **Resources and scaling — complete** — requests, limits, Metrics Server, and HPA.
7. **Traffic and configuration — complete** — Ingress, Secrets, and internal DNS.
8. **Release operations — complete** — rolling updates, failed deployments, and rollbacks.
9. **Helm packaging — complete** — reusable, validated application chart.
10. **CI/CD — complete** — tests and an ephemeral kind deployment in GitHub Actions.
11. **Failure practice — complete** — reproduce and diagnose common Kubernetes failures.
12. **Final review — complete** — fresh-checkout CI, integration and security review, documentation audit, and portfolio handoff.
