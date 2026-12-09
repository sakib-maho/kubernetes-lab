# Production considerations

This repository is a local learning lab. The items below are recommendations for a production design; they are **not implemented or claimed as project features**.

## Platform and availability

- Use a managed Kubernetes service with supported versions, multiple availability zones, managed control-plane upgrades and tested node replacement.
- Run multiple application replicas with topology constraints, PodDisruptionBudgets and capacity for a zone or node failure.
- Replace the single PostgreSQL Pod and ephemeral Redis with managed or operator-managed, highly available services. Define recovery objectives before choosing the design.

## Data protection

- Use encrypted, replicated storage classes with volume snapshots. Back up PostgreSQL logically and physically, keep copies outside the cluster, and test restores on a schedule.
- Define Redis persistence and recovery requirements explicitly; this lab treats Redis as a disposable counter.

## Secrets and supply chain

- Use an external secret manager with workload identity and rotation instead of environment-file generation.
- Build immutable images in CI, scan dependencies and images, generate an SBOM, sign images, verify provenance at admission, and deploy by digest from a private registry.
- Enforce admission policies for non-root execution, read-only filesystems, dropped capabilities, resource limits and approved registries.

## Networking and access

- Terminate TLS with trusted certificates, restrict public endpoints, apply default-deny ingress and egress policies, and use a production-supported CNI and ingress or Gateway implementation.
- Integrate cluster authentication with the organization identity provider. Grant namespace-scoped, least-privilege RBAC and audit privileged access.

## Operations

- Export structured logs, Kubernetes events, metrics and traces to durable systems. Alert on user-visible symptoms, saturation, rollout failure, certificate expiry and backup failure.
- Use separate environments, protected branches, reviewed promotion, deployment approvals and rollback/runbooks. Test upgrades, disaster recovery and failure scenarios away from production first.

## Differences from this lab

kind, local-path storage, locally generated credentials, self-signed TLS, one database replica and public-registry pulls are appropriate for this disposable lab only. The CI cluster validates manifests and behavior, but it does not establish production capacity, security compliance, availability or performance.
