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
- **No conditional `{{- if }}` around required values.** Each chart knows at authoring time whether it has a ConfigMap and/or Secret, so its Deployment's `envFrom` lists exactly the refs that exist (`secretRef` only, `configMapRef` only, or both) with no guards. Drop the ConfigMap/Secret template entirely for charts that don't need it. `{{- with }}` is reserved for genuinely optional values (`additionalEnv`, `resources`).
- Health probes are **TCP** on the HTTP port (`/health` is only mapped in Development).
- External exposure uses **Gateway API `HTTPRoute`**, never `Ingress`. The `httpRoute` values reference a parent `Gateway` (`parentRefs`); TLS is configured on the Gateway, not the route.

### GitOps with FluxCD (`flux/`)

- **One resource per file**, organized **by component** — never multi-resource catch-all files.
- **Base + per-environment overlays.** `flux/clusters/<env>/` (e.g. `dev`, `prd`) is the bootstrap entrypoint and holds the Flux `Kustomization`/`GitRepository` objects. Reusable manifests live in `flux/infrastructure/base/<component>/` and `flux/apps/base/<app>/`; thin overlays `flux/infrastructure/<env>/` and `flux/apps/<env>/` aggregate the base via `resources: [../base/...]` (and add env-specific patches there, not in `base`).
- **Operators are separate from the instances they manage.** `flux/infrastructure/base/operators/` installs the HelmRelease-based operators (cert-manager, CloudNativePG, OT-Container-Kit Redis, Traefik) — each its own file, with a **pinned `chart.spec.version`**. Each instance has its own component folder (e.g. `flux/infrastructure/base/rabbitmq/` → `cluster.yaml`, `secret.yaml`, `user.yaml`, `permission.yaml`).
- **Prefer Kubernetes operators** for infrastructure where one exists: **CloudNativePG** (PostgreSQL), **RabbitMQ Cluster Operator + Messaging Topology Operator**, **OT-Container-Kit Redis Operator**, **cert-manager**.
- **RabbitMQ operators come from the official release manifests, not Bitnami** (Bitnami's catalog was deprecated in 2025). They live in `flux/infrastructure/base/rabbitmq-operators/`, referenced **pinned by release tag** (the Topology Operator uses the `-with-certmanager` variant), and applied by their own Flux Kustomization.
- **Application layer:** each `flux/apps/base/<app>/` holds a `helmrelease.yaml` (+ `kustomization.yaml`) whose `HelmRelease` references the local chart `./helm/<app>` via the `flux-system` GitRepository and overrides `connectionStrings` to point at the operator-provisioned services (`eshop-pg-rw`, `eshop-rabbit`, `eshop-redis`).
- **Gateway API implementation is Traefik v3** (GatewayClass `traefik`) — not NGINX. Gateway API CRDs are applied via a dedicated Flux Kustomization sourced from the upstream `gateway-api` repo.
- Flux ordering via `dependsOn`: `gateway-api-crds → operators → rabbitmq-operators → infrastructure (instances) → apps`.
- Secrets are committed in cleartext **for the training context only**; real deployments must use SOPS or Sealed Secrets. CNPG needs a pgvector-enabled image for Catalog.API (`CREATE EXTENSION vector`).
