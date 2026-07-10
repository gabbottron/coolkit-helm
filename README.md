# coolkit-helm

Helm chart for deploying the `coolkit` internal HTTP API service to Kubernetes.

This repository is intentionally small for the take-home exercise: it contains a
production-shaped chart and an RFC explaining the main design decisions,
assumptions, and operational model.

## Chart contents

The chart deploys:

- `Deployment` for the coolkit API pods.
- `Service` exposing HTTP on port `8080` and observability on port `2345`.
- Headless `Service` for pod-to-pod peer discovery inside the cluster.
- KEDA `ScaledObject` using the `metrics-api` scaler.
- `PodDisruptionBudget` for voluntary disruption protection.
- Optional Prometheus Operator `ServiceMonitor`.

## Rendering or installing

Set `image.tag` to the immutable SHA tag being deployed.

Local validation helpers are available through `make`:

```sh
make lint
make template
make check
make install-help
```

`make check` requires access to a Kubernetes cluster with the KEDA CRDs
installed because it creates/configures the target namespace and runs
server-side dry-runs.

```sh
helm template coolkit ./charts/coolkit \
  --namespace coolkit \
  --set image.tag=sha-abc123
```

```sh
helm upgrade --install coolkit ./charts/coolkit \
  --namespace coolkit \
  --create-namespace \
  --set image.tag=sha-abc123
```

For a GitOps deployment, the same value should be committed through the
environment-specific values file or ArgoCD Application parameters.

## Important values

| Value | Default | Purpose |
| --- | --- | --- |
| `image.repository` | `gcr.io/example/coolkit` | Container image repository. |
| `image.tag` | required | Immutable SHA image tag to deploy. |
| `resources.requests.cpu` | `2` | CPU requested per pod. |
| `resources.requests.memory` | `4Gi` | Memory requested per pod. |
| `deployment.strategy.rollingUpdate.maxUnavailable` | `10%` | Limits unavailable pods during rollout. |
| `deployment.strategy.rollingUpdate.maxSurge` | `10%` | Limits extra pods created during rollout. |
| `keda.minReplicaCount` | `10` | Minimum coolkit instances. |
| `keda.maxReplicaCount` | `100` | Maximum coolkit instances. |
| `keda.metricsApi.url` | prompt-provided scaler URL | Metrics API endpoint for scaling. |
| `keda.metricsApi.valueLocation` | `value` | JSON field KEDA reads from the scaler response. |
| `database.existingSecret` | empty | Existing Secret containing the database URL. |
| `serviceMonitor.enabled` | `false` | Enables Prometheus Operator scraping. |
| `topologySpreadConstraints` | `[]` | Optional pod spreading rules for node/zone availability. |

## Database configuration

Database creation and lifecycle management are out of scope for this exercise.
The chart accepts an existing Kubernetes Secret and injects `DATABASE_URL` when
`database.existingSecret` is set.

Example:

```sh
helm upgrade --install coolkit ./charts/coolkit \
  --namespace coolkit \
  --set image.tag=sha-abc123 \
  --set database.existingSecret=coolkit-database
```

In a GCP production environment, Cloud SQL access would normally be wired through
the platform's standard pattern, such as private IP, Cloud SQL Auth Proxy, or a
language connector with Workload Identity.

## More detail

See [RFC.md](./RFC.md) for design decisions, operations notes, and the
multi-cluster expansion plan.

## Validation scope

This exercise does not include access to the real coolkit image, scaler service,
Cloud SQL instance, or Fathom-specific platform conventions. I treated those as
external integration points and focused local validation on the Helm and
Kubernetes packaging.

Validated locally:

- Helm chart linting.
- Helm template rendering.
- Kubernetes server-side dry-run against a local kind cluster.
- Helm server-side dry-run.
- Real Helm install/upgrade lifecycle with KEDA installed.
- Service selectors, headless Service shape, PDB creation, and KEDA
  `ScaledObject` acceptance.

Validation commands used:

```sh
helm repo add kedacore https://kedacore.github.io/charts
helm repo update kedacore
helm upgrade --install keda kedacore/keda \
  --namespace keda \
  --create-namespace \
  --wait \
  --timeout 3m

kubectl create namespace coolkit --dry-run=client -o yaml | kubectl apply -f -

helm lint charts/coolkit --set image.tag=sha-localtest
helm template coolkit charts/coolkit \
  --namespace coolkit \
  --set image.tag=sha-localtest > /tmp/coolkit-default.yaml

kubectl apply --dry-run=server --validate=true -f /tmp/coolkit-default.yaml

helm upgrade --install coolkit charts/coolkit \
  --namespace coolkit \
  --set image.tag=sha-localtest \
  --dry-run=server \
  --debug

helm upgrade --install coolkit charts/coolkit \
  --namespace coolkit \
  --set image.tag=sha-localtest \
  --set keda.enabled=false \
  --set replicaCount=0

kubectl get all,pdb,scaledobject -n coolkit
helm uninstall coolkit -n coolkit
```

Not validated locally:

- The real `gcr.io/example/coolkit:<sha>` image startup behavior.
- Runtime health and metrics behavior of the actual application.
- The production scaler endpoint response contract.
- Cloud SQL connectivity.
- Fathom-specific Prometheus, networking, and Workload Identity conventions.
