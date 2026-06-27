# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this is

eShop is a reference .NET 9 e-commerce application built as a set of independent services orchestrated with [.NET Aspire](https://learn.microsoft.com/dotnet/aspire/). It uses .NET 9 (`global.json` pins SDK `9.0.200`, `rollForward: latestFeature`, prerelease allowed) and Aspire 9.2.

**Aspire is for local development only, not for deployment.** `src/eShop.AppHost` (the Aspire AppHost) wires up containers (Redis, RabbitMQ, PostgreSQL/pgvector) and projects together so the whole system runs with one command on a dev machine. It is not the production deployment mechanism — production runs as separately containerized/orchestrated services, and the AppHost wiring (`WithReference`, `WaitFor`, injected endpoint env vars) should be treated as dev-time convenience, not the source of truth for deployment topology. When generating Docker/Kubernetes deployment artifacts, derive service config (connection strings, service URLs, identity endpoints) explicitly rather than relying on Aspire's injection.

## Commands

NuGet feeds require auth; ensure `dotnet restore` works before building.

```powershell
# Build the whole solution
dotnet build eShop.sln

# Build just the web slice (what CI builds — faster, excludes mobile/MAUI)
dotnet build eShop.Web.slnf

# Run the entire app locally via Aspire (requires Docker Desktop running)
dotnet run --project src/eShop.AppHost/eShop.AppHost.csproj
# Then open the Aspire dashboard at the "Login to the dashboard at: ..." URL printed to the console.

# Run all tests
dotnet test eShop.sln

# Run a single test project
dotnet test tests/Ordering.UnitTests/Ordering.UnitTests.csproj

# Run a single test by name (xUnit / MSTest)
dotnet test tests/Ordering.UnitTests/Ordering.UnitTests.csproj --filter "FullyQualifiedName~MyTestName"
```

- **Functional tests require Docker** — `Catalog.FunctionalTests` and `Ordering.FunctionalTests` spin up the Aspire host with real test containers. Unit tests (`Basket.UnitTests`, `Ordering.UnitTests`, `ClientApp.UnitTests`) do not.
- `TreatWarningsAsErrors` is on globally (`Directory.Build.props`) — warnings break the build.
- Package versions are centrally managed in `Directory.Packages.props` (Central Package Management). Do not put version numbers in individual `.csproj` files; add/bump versions there.
- E2E: Playwright tests live in `e2e/` (`playwright.config.ts`, driven via `package.json`). CI sets `ESHOP_USE_HTTP_ENDPOINTS=1` to force HTTP endpoints.

## Architecture

Services live under `src/`. Each backend service is an independent ASP.NET Core project; the WebApp (Blazor) is the primary UI.

- **Catalog.API** — product catalog; uses PostgreSQL with pgvector for AI/semantic search. Optional OpenAI/Ollama integration (off by default; toggle `useOpenAI`/`useOllama` in the AppHost `Program.cs`).
- **Basket.API** — shopping basket; gRPC + Redis backed.
- **Ordering** — split into three projects following DDD layering: **Ordering.Domain** (aggregates, domain events, no infra dependencies), **Ordering.Infrastructure** (EF Core, PostgreSQL, the **EF migrations live here / are run by Ordering.API**), and **Ordering.API** (endpoints/application layer). `OrderProcessor` waits for `Ordering.API` at startup because that's what applies migrations.
- **Identity.API** — Duende IdentityServer; issues tokens for all other services and the apps. It holds callback URLs to every app (a deliberate cyclic reference in the AppHost wiring).
- **Webhooks.API** / **WebhookClient** — webhook subscriptions and a sample subscriber.
- **PaymentProcessor**, **OrderProcessor** — background workers that react to integration events.
- **WebApp** — Blazor storefront. **WebAppComponents** — shared Razor components. **Mobile.Bff.Shopping** — backend-for-frontend reverse proxy aggregating Catalog/Ordering/Basket/Identity for mobile. **HybridApp** / **ClientApp** — .NET MAUI mobile client (only built via the full `eShop.sln`, not the `.Web.slnf`).

### Cross-cutting

- **EventBus / EventBusRabbitMQ** — services communicate asynchronously via integration events over RabbitMQ. `IntegrationEventLogEF` provides the transactional outbox (events are persisted alongside domain state and published reliably). When adding a feature that crosses service boundaries, prefer integration events over direct calls.
- **eShop.ServiceDefaults** — shared cross-cutting setup (OpenTelemetry, health checks, service discovery, default auth, resilient HTTP clients). Every service references it and calls its `AddServiceDefaults()`-style extensions. Put new shared infra concerns here, not in individual services.
- **Shared** — small shared primitives used across services.

### Data & infra (dev)

Provisioned by the AppHost as containers: **PostgreSQL** (image `ankane/pgvector`) hosts `catalogdb`, `identitydb`, `orderingdb`, `webhooksdb`; **Redis** backs the basket; **RabbitMQ** is the event bus (persistent container lifetime). In production these are external managed services — wire connection strings explicitly.

## Deployment & GitOps conventions

These are the established conventions for the containerization and deployment artifacts in this repo. Follow them when adding or modifying deployment assets.

### Docker

- One `Dockerfile` per deployable app, living in the app's project folder (`src/<App>/Dockerfile`). The 10 deployable services are: Catalog.API, Basket.API, Identity.API, Ordering.API, OrderProcessor, PaymentProcessor, Webhooks.API, WebhookClient, WebApp, Mobile.Bff.Shopping. Class libraries, the MAUI clients, and `eShop.AppHost` are **not** containerized.
- **Build context is the repo root** (services share `Directory.Packages.props` / `Directory.Build.props` and common projects). Always build with `-f src/<App>/Dockerfile .`.
- Multi-stage build, fine-grained layer caching: copy `Directory.*.props` + `global.json` + the **csproj of the dependency closure only**, `dotnet restore`, then copy **only the source folders in the dependency closure** (never `COPY src/ src/`) before `dotnet publish`. Keep `.dockerignore` at the root tight (excludes `bin`/`obj`, `.git`, non-deployable projects, tests).
- Build all images at once with **`docker buildx bake`** (`docker-bake.hcl` at the root): targets `eshop/<service>:<tag>`, override via `REGISTRY`/`TAG` env vars.

### Helm (`helm/`)

- **One independent chart per application** (`helm/<app>/`). No umbrella/parent chart; charts are deployed individually.
- **Templates are duplicated per chart** (self-contained) — preferred over a shared library chart. Each chart's `_helpers.tpl` defines names **prefixed by the chart name** (`<chart>.fullname`, `<chart>.labels`, …), not a shared `eshop.*` prefix.
- Service/Deployment name = chart name **without** release prefix (`<chart>.fullname` = `.Chart.Name`), because services call each other by .NET service-discovery name (e.g. `http://catalog-api`).
- **Infrastructure is assumed external** to the charts: connection strings are supplied via `values.connectionStrings`, not provisioned by the charts.
- **Configuration is explicit, never freeform.** Non-sensitive config goes to a per-chart **ConfigMap** (`values.config.*`), connection strings to a per-chart **Secret** (`values.connectionStrings.*`); both are consumed by the Deployment via `envFrom`. Each `configmap.yaml`/`secret.yaml` lists **one explicit key per line** (e.g. `Identity__Url: {{ .Values.config.identityUrl | quote }}`, `ConnectionStrings__eventbus: {{ .Values.connectionStrings.eventbus | b64enc | quote }}`) — no `range` loops over freeform maps, so the exact env vars are unambiguous. `values.additionalEnv` (a list, default `[]`) is the only freeform escape hatch.
- **`externalSecret.enabled` toggle (default `false`).** Each chart's `secret.yaml` is wrapped in `{{- if not .Values.externalSecret.enabled }}` — the one sanctioned conditional. When `true`, the chart does **not** render its Secret and `connectionStrings` is ignored; a same-named Secret is expected to be provided externally (by an `ExternalSecret`, see GitOps). The Deployment's `envFrom.secretRef` still points at that name either way.
- **No conditional `{{- if }}` around required values.** Each chart knows at authoring time whether it has a ConfigMap and/or Secret, so its Deployment's `envFrom` lists exactly the refs that exist (`secretRef` only, `configMapRef` only, or both) with no guards. Drop the ConfigMap/Secret template entirely for charts that don't need it. `{{- with }}` is reserved for genuinely optional values (`additionalEnv`, `resources`).
- Health probes are **TCP** on the HTTP port (`/health` is only mapped in Development).
- External exposure uses **Gateway API `HTTPRoute`**, never `Ingress`. The `httpRoute` values reference a parent `Gateway` (`parentRefs`); TLS is configured on the Gateway, not the route.

### GitOps with FluxCD (`flux/`)

- **One resource per file**, organized **by component** — never multi-resource catch-all files.
- **Kustomize Components as the primary composition unit.** Reusable bundles live in `flux/infrastructure/components/<name>/` and `flux/apps/components/<app>/` as `kind: Component` (`apiVersion: kustomize.config.k8s.io/v1alpha1`). Components cannot be applied standalone — they are included via `components:` from an environment overlay (`kind: Kustomization`).
- **Components are pure leaves — no transitive `components:` inside a component.** Kustomize does not deduplicate resources that come from different transitive chains, so self-sufficient bundles would produce duplicate-resource errors. All dependencies are listed directly at the overlay level; inter-component dependencies are documented as comments only.
- **There is a single environment: `formation`.** Overlays live at `flux/infrastructure/formation/operators/`, `flux/infrastructure/formation/instances/`, and `flux/apps/formation/` (each a `kind: Kustomization` that aggregates components via `components:`). The infra layer is **split into two overlays — `operators/` and `instances/`** — so operators (and their admission webhooks) reach Ready before the Custom Resources they validate are created. Components can be commented in/out of an overlay's `components:` list to toggle optional pieces (gateway, tekton, lgtm-stack, local-registry are off by default).
- **`flux/clusters/formation/`** is the Flux bootstrap entrypoint: `sources.yaml` (the `gateway-api` `GitRepository`), `infrastructure.yaml` (the `gateway-api-crds → infrastructure-operators → infrastructure-instances` Flux `Kustomization`s), and `apps.yaml` (the `apps` Flux `Kustomization`). Ordering is `dependsOn` + `wait: true` between these four Flux Kustomizations; the `flux-system` `GitRepository` (repo root) is created by `flux bootstrap`.
- **Infrastructure component catalog (`flux/infrastructure/components/`):**
  - `operators/cert-manager`, `operators/cloudnative-pg`, `operators/rabbitmq`, `operators/redis`, `operators/traefik`, `operators/opentelemetry`, `operators/external-secrets` — one HelmRelease per operator, pinned chart version.
  - `operators/tekton` — **Tekton Operator** (vendored official release manifests, pinned `v0.75.0`; no official Helm chart exists) + a single `TektonConfig` CR (`profile: all` → Pipelines + Triggers + Chains + Dashboard).
  - `tekton-ci/` — CI/CD resources (Tekton `Task`s, the `eshop-ci` `Pipeline`, RBAC, registry/webhook Secrets, `Triggers` + `EventListener`, and Gateway `HTTPRoute`/`ReferenceGrant` exposing the EventListener and Dashboard).
  - `namespaces/` — all namespaces (`eshop`, `monitoring`, `registry`, `tekton-ci`) centralized here; never define namespaces inside other components.
  - `cert-manager/` — the self-signed `ClusterIssuer` (`eshop-selfsigned`). The ACME DNS-01 issuer (`letsencrypt-dns01`) is an **overlay-level resource** (`flux/infrastructure/formation/instances/clusterissuer-dns01.yaml`), not a component, since it carries env-specific Azure DNS settings.
  - `azure-workload-identity/` — Azure Workload Identity webhook only.
  - `external-secrets/` — Azure Key Vault `ClusterSecretStore` (Workload Identity) + one `ExternalSecret` per app.
  - `external-secrets-cluster/` — **alternative** secrets source: a Kubernetes-provider `SecretStore` that reads the operator-managed Secrets (CNPG `eshop-pg-superuser`, RabbitMQ `eshop-rabbit-default-user`) and assembles connection strings via templating. Produces the **same target Secrets** as `external-secrets/` → include exactly **one** of the two in the overlay.
  - `gateway/` — Gateway API `Gateway` resource (GatewayClass `traefik`).
  - `postgresql/`, `rabbitmq/`, `redis/` — operator-managed instances.
  - `otel-collector/` — `OpenTelemetryCollector` CR.
  - `lgtm-stack/` — kube-prometheus-stack + Loki + Tempo HelmReleases.
  - `local-registry/` — Harbor HelmRelease.
- **Prefer Kubernetes operators** for infrastructure where one exists: **CloudNativePG** (PostgreSQL), **RabbitMQ Cluster Operator + Messaging Topology Operator**, **OT-Container-Kit Redis Operator**, **cert-manager**, **OpenTelemetry Operator**, **External Secrets Operator**, **Tekton Operator** (CI/CD).
- **RabbitMQ and Tekton come from the official release manifests, not a Helm chart** (no maintained official chart exists for either — the only Tekton charts are archived/partial). Manifests are vendored into the component dir and pinned by release tag, then driven by a CR (`RabbitmqCluster`, `TektonConfig`).
- **Secrets via External Secrets Operator (ESO).** Each app's `HelmRelease` sets `externalSecret.enabled: true` (so the chart skips its own Secret), and an `ExternalSecret` materializes a same-named Secret. Two interchangeable sources exist (`external-secrets/` from Azure Key Vault, `external-secrets-cluster/` from in-cluster operator Secrets) — pick one per overlay.
- **CI/CD is Tekton.** Images are built with **Buildah** (rootless/OCI, one matrixed `TaskRun` per image — Buildah, not `docker buildx bake`, since there is no Docker daemon in-cluster), Helm charts are `helm package`d and pushed as **OCI artifacts**, both to the internal **Harbor** (`harbor.registry.svc.cluster.local`, HTTP/`--plain-http`). Pipelines are triggered by **GitHub push webhooks** via a Tekton `EventListener` exposed through the Gateway, or run manually with `tkn`/`kubectl`.
- **Application layer:** each `flux/apps/components/<app>/kustomization.yaml` is a `kind: Component` containing one `helmrelease.yaml`. The `HelmRelease` references `./helm/<app>` via the `flux-system` GitRepository and sets `externalSecret.enabled: true`; connection strings are supplied by ESO (or by a per-app overlay patch, e.g. `flux/apps/formation/basket-api/patch.yaml`) pointing at operator-provisioned services (`eshop-pg-rw`, `eshop-rabbit`, `eshop-redis`). The `flux/apps/formation/` overlay composes these components and patches all `eshop` HelmReleases with the OTLP endpoint (`patches/otlp.yaml`).
- **Environment-specific values via patches**, never in components. Patches reference a `patches/<file>.yaml` file (strategic merge or JSON patch). Strategic merge is preferred — it creates missing paths automatically, whereas JSON `op: add` fails if a parent key is absent. Infra patches (`flux/infrastructure/formation/instances/patches/`) carry the Azure tenant/MI client-ids for cert-manager, the Workload Identity webhook, and the Key Vault store.
- **Gateway API implementation is Traefik v3** (GatewayClass `traefik`) — not NGINX. Gateway API CRDs are applied via a dedicated Flux Kustomization sourced from the upstream `gateway-api` repo.
- **Secrets encryption: SOPS with Azure Key Vault.** The root `.sops.yaml` encrypts files matching `*.azure.(yaml|yml|env)` with the Key Vault `sops-key`. Plain (non-`*.azure.*`) secrets remain in cleartext **for the training context only**; real deployments must encrypt everything (SOPS or Sealed Secrets). CNPG needs a pgvector-enabled image for Catalog.API (`CREATE EXTENSION vector`).

### OpenTelemetry in Helm charts

All 10 application charts expose an `OTLP` block in `values.yaml`:

```yaml
OTLP:
  endpoint: ""
  protocol: "grpc"
  serviceName: ""
```

When `OTLP.endpoint` is set, the Deployment injects `OTEL_EXPORTER_OTLP_ENDPOINT`, `OTEL_EXPORTER_OTLP_PROTOCOL`, and `OTEL_SERVICE_NAME` (defaults to `.Chart.Name`). The `otel-collector` Kustomize Component sets these values cluster-wide via a strategic merge patch on all `HelmRelease` objects in the `eshop` namespace.
