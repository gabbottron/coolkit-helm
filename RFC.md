# Coolkit Kubernetes Deployment RFC

## Goal

Deploy `coolkit`, an internal HTTP API service, to a single Kubernetes cluster
with production-oriented defaults for scheduling, pod discovery, autoscaling,
observability, and database connectivity.

This solution is scoped for a two-hour take-home exercise. It is intentionally
platform-light: the chart exposes integration points that a real Fathom platform
would connect to existing conventions.

## Requirements

- Service name: `coolkit`.
- Image: `gcr.io/example/coolkit`.
- Deployments use immutable SHA image tags.
- Each pod requires 2 CPU and 4Gi memory.
- HTTP API listens on port `8080`.
- Observability endpoint listens on port `2345`.
- Health endpoint: `/healthz`.
- Metrics endpoint: `/metrics`.
- Pods need intra-cluster peer communication for a distributed in-memory cache.
- Scale between 10 and 100 instances.
- Scaling source: KEDA metrics API endpoint
  `http://scaler.production.svc.cluster.local/estimate/coolkit`.
- Cloud SQL is required for persistence, but database creation is out of scope.

## Proposed Architecture

The Helm chart creates:

- A `Deployment` for coolkit pods.
- A normal `ClusterIP` Service for application and observability ports.
- A headless Service for peer discovery through Kubernetes DNS.
- A KEDA `ScaledObject` using the `metrics-api` scaler.
- A `PodDisruptionBudget` to reduce availability loss during voluntary
  disruption.
- An optional `ServiceMonitor` for Prometheus Operator based scraping.
- A `ServiceAccount` with annotation support for Workload Identity or similar
  platform integrations.

## Design Decisions

### Deployment vs StatefulSet

The chart uses a `Deployment` because the prompt requires pod-to-pod
communication, but does not say the cache requires stable pod identity, ordered
startup, ordered shutdown, or per-pod storage.

The headless Service gives coolkit a stable DNS name that resolves to peer pod
IPs:

```text
<release>-coolkit-peers.<namespace>.svc.cluster.local
```

If coolkit cache membership requires stable peer names such as
`coolkit-0.coolkit-peers`, I would switch to a `StatefulSet`.

### Headless Service For Peer Discovery

The headless Service is separate from the normal client Service. This keeps
client traffic and peer discovery conceptually separate while using standard
Kubernetes DNS instead of baking cluster membership into static config.

### KEDA Metrics API Scaling

KEDA owns the replica count when `keda.enabled=true`, so the Deployment omits
`spec.replicas` in that mode. This avoids a common source of drift where Helm
keeps resetting the replica count that the autoscaler is trying to manage.

The chart uses KEDA's `metrics-api` trigger with:

- `url`: the scaler endpoint from the prompt.
- `valueLocation`: the field to read from the scaler response.
- `targetValue`: the desired target value for scaling.

The prompt does not specify the scaler response shape or target value, so those
are chart values. The defaults are placeholders that should be confirmed with
the scaler owner before production use.

### Resource Defaults

The chart requests 2 CPU and 4Gi memory per pod to satisfy the scheduling
requirement. It sets a 4Gi memory limit but does not set a CPU limit by default.

Reasoning: memory limits protect the node from runaway memory usage. CPU limits
can throttle high-throughput HTTP services and turn bursts into latency, so the
default lets the scheduler reserve 2 CPU without imposing a hard CPU cap.

### Rollout Strategy

The Deployment uses an explicit rolling update strategy with `maxUnavailable:
10%` and `maxSurge: 10%`.

The Kubernetes default allows 25% unavailable and 25% surge. That may be fine
for stateless services, but coolkit has a distributed in-memory cache, so
changing too many pods at once could increase cache churn, rebalancing, reduced
hit rate, or backend load. The chosen values are conservative defaults and
should be tuned against actual cache membership behavior and available cluster
capacity.

The PDB and rollout strategy solve different problems: the PDB limits voluntary
evictions, while the rollout strategy limits how aggressively the Deployment
controller replaces pods during an application rollout.

### Scheduling Spread

The chart exposes `topologySpreadConstraints` but does not set a hard default.
For a service running 10-100 replicas with 2 CPU and 4Gi memory per pod,
production values should normally spread pods across nodes and, where
available, zones to reduce correlated failure. The exact topology keys and
strictness depend on the target cluster layout and capacity.

### Cloud SQL

The chart does not create or manage Cloud SQL resources. It supports injecting a
database URL from an existing Secret.

In production on GCP, I would expect one of these platform-standard patterns:

- Private IP connectivity to Cloud SQL.
- Cloud SQL Auth Proxy sidecar.
- Language-specific Cloud SQL connector with Workload Identity.

I did not hard-code one pattern because the prompt does not specify Fathom's
existing GCP conventions.

### Observability

The Deployment uses `/healthz` on the observability port for startup, liveness,
and readiness. A startup probe gives the service time to initialize database
connections, warm up, and join cache membership before liveness restarts are
allowed.

Using the same endpoint for liveness and readiness is an assumption based on the
prompt. Ideally, readiness should reflect whether the pod can serve traffic,
including required cache/database dependencies, while liveness should indicate
only whether the process needs restarting. If `/healthz` cannot express both
semantics safely, coolkit should expose separate endpoints.

The normal Service exposes both the HTTP and observability ports inside the
cluster.

`ServiceMonitor` is disabled by default because it requires the Prometheus
Operator CRDs to exist in the target cluster. When enabled, it scrapes `/metrics`
on port `2345`.

Recommended alerts:

- High HTTP 5xx rate.
- Elevated request latency.
- Pod restart loop or high restart count.
- KEDA scaler errors.
- Replica count pinned at `keda.maxReplicaCount`.
- Low available replicas or PDB blocking planned maintenance.
- Database connection saturation.
- Cache peer discovery or membership failures.

## Operations

### Validation Scope

I validated the chart mechanics locally with Helm linting, template rendering,
Kubernetes server-side dry-run, Helm server-side dry-run, and a real Helm
install/upgrade lifecycle in a local kind cluster with KEDA installed.

Full application runtime validation requires Fathom-owned dependencies that are
not part of the exercise: the real coolkit image, the scaler endpoint response
contract, database credentials/connectivity, and platform observability/network
conventions.

### Deployment

Deployments should update only the immutable image SHA tag:

```sh
helm upgrade --install coolkit ./charts/coolkit \
  --namespace coolkit \
  --set image.tag=sha-abc123
```

With ArgoCD, the same change should flow through Git by updating the image tag in
the environment-specific values source.

### Rollback

Rollback is a Git revert or Helm rollback to the previous SHA tag. Because tags
are immutable, the previous release should point to exactly the same image bits
it previously ran.

### Maintenance

The PDB defaults to `minAvailable: 80%`, which allows voluntary disruption while
keeping most replicas available. Node maintenance still needs enough spare
cluster capacity to reschedule pods with 2 CPU and 4Gi requests.

The PDB protects against voluntary eviction, but it is not a substitute for a
conservative Deployment rollout strategy and does not protect against sudden
node failure.

### Scaling Failure Modes

If the scaler endpoint becomes unavailable, KEDA may be unable to compute the
desired replica count. Operationally, this should page or alert before it causes
capacity issues. A manual mitigation is to temporarily disable KEDA and set
`replicaCount` to a known safe value.

## Multi-Cluster Expansion

Given existing ArgoCD usage, I would scale this from one cluster to many clusters
with ArgoCD `ApplicationSet`.

The chart should remain cluster-agnostic. Cluster-specific values should live
outside the chart and set:

- Region or cluster labels.
- Image tag promoted to that environment.
- KEDA scaler endpoint if region-specific.
- Database Secret name or connectivity settings.
- ServiceMonitor labels required by the local Prometheus installation.
- Scheduling constraints for the cluster.

Traffic should be handled outside this chart by the existing ingress or global
load-balancing layer. The distributed in-memory cache should be treated as
cluster-local unless the application explicitly supports cross-cluster cache
membership.

The Cloud SQL strategy is the largest multi-cluster design question. Depending
on product requirements, options include a single primary database, regional read
replicas, or region-local databases with application-level replication.

## Intentionally Not Included

These are reasonable production concerns, but I left them out of the default
chart because the prompt does not provide enough platform context:

- `NetworkPolicy`: useful, but easy to make wrong without knowing namespace
  labels, Prometheus placement, database egress, and peer traffic rules.
- Cloud SQL resource creation: explicitly out of scope.
- A mandatory Cloud SQL Auth Proxy sidecar: viable on GCP, but this should
  follow Fathom's standard database connectivity pattern.
- Ingress or external load balancing: the service is described as an internal
  backend service.
- Canary rollout controller integration: useful future improvement, but not
  needed to satisfy the exercise.

## Assumptions And Open Questions

- The coolkit image can run with a read-only root filesystem.
- The scaler endpoint returns a numeric value in a response shape compatible
  with KEDA `metrics-api`.
- The correct `valueLocation` and `targetValue` need confirmation.
- The cache can discover peers from DNS A records and does not need stable pod
  names.
- Prometheus Operator may or may not be installed, so `ServiceMonitor` is
  optional.
- Cloud SQL connectivity should follow Fathom's existing platform pattern.
