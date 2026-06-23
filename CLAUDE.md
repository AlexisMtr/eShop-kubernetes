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
