# Déploiement GitOps eShop avec FluxCD

Déploiement de eShop selon les principes GitOps : l'état désiré du cluster est
décrit dans ce dépôt et réconcilié en continu par FluxCD.

## Modèle de composition

**Composants Kustomize + overlays d'environnement**, **une ressource Kubernetes par fichier**.

- Les briques réutilisables sont des **`kind: Component`** (`kustomize.config.k8s.io/v1alpha1`)
  dans `infrastructure/components/<nom>/` et `apps/components/<app>/`. Un composant ne
  s'applique pas seul : il est inclus via `components:` depuis un overlay.
- **Les composants sont des feuilles** : pas de `components:` transitif (Kustomize ne
  dédoublonne pas les ressources venant de chaînes différentes → erreurs de doublon). Toutes
  les dépendances sont listées au niveau de l'overlay ; les dépendances inter-composants sont
  documentées en commentaire uniquement.
- **Un seul environnement : `formation`.** Les overlays (`kind: Kustomization`) agrègent les
  composants et portent les valeurs spécifiques à l'environnement (patches).
- On active/désactive une brique optionnelle en (dé)commentant sa ligne dans le `components:`
  de l'overlay (gateway, tekton, lgtm-stack, local-registry sont off par défaut).

## Arborescence

```
flux/
├── clusters/
│   └── formation/                     # Point d'entrée Flux (bootstrap)
│       ├── sources.yaml               # GitRepository gateway-api (CRDs Gateway API)
│       ├── infrastructure.yaml        # Kustomizations Flux : crds -> operators -> instances
│       └── apps.yaml                  # Kustomization Flux apps -> ./flux/apps/formation
├── infrastructure/
│   ├── components/                    # Briques d'infra réutilisables (kind: Component)
│   │   ├── operators/                 # cert-manager, cloudnative-pg, rabbitmq, redis,
│   │   │                              #   traefik, opentelemetry, external-secrets, tekton
│   │   ├── namespaces/                # eshop, monitoring, registry, tekton-ci
│   │   ├── cert-manager/              # ClusterIssuer self-signed (eshop-selfsigned)
│   │   ├── azure-workload-identity/   # webhook Azure Workload Identity
│   │   ├── external-secrets/          # ESO + Azure Key Vault (ClusterSecretStore + ExternalSecret)
│   │   ├── external-secrets-cluster/  # ESO + provider Kubernetes (ALTERNATIVE : secrets opérateurs)
│   │   ├── gateway/                   # Gateway API (GatewayClass traefik)
│   │   ├── postgresql/                # CNPG : Cluster + Database ×4 + secret
│   │   ├── rabbitmq/                  # RabbitmqCluster + user/permission/secret
│   │   ├── redis/                     # instance Redis (opérateur OT-Container-Kit)
│   │   ├── otel-collector/            # OpenTelemetryCollector (CR)
│   │   ├── lgtm-stack/                # kube-prometheus-stack + Loki + Tempo
│   │   ├── local-registry/            # Harbor (HelmRelease)
│   │   └── tekton-ci/                 # Tasks, Pipeline eshop-ci, Triggers, EventListener…
│   └── formation/                     # Overlays d'infra (kind: Kustomization)
│       ├── operators/                 # couche opérateurs (webhooks Ready avant les CR)
│       └── instances/                 # couche instances (CR) + clusterissuer-dns01.yaml + patches/
└── apps/
    ├── components/                    # 1 dossier par application (helmrelease.yaml) — 10 apps
    │   └── catalog-api/ … (10 applications)
    └── formation/                     # Overlay apps : compose les composants + patches/ (OTLP…)
```

## Ordonnancement (dépendances Flux)

```
gateway-api-crds  ->  infrastructure-operators  ->  infrastructure-instances  ->  apps
```

Quatre `Kustomization` Flux chaînées par `dependsOn` + `wait: true`. La séparation
**operators / instances** garantit que les opérateurs (et leurs webhooks d'admission) sont
sains **avant** que leurs Custom Resources (Cluster/Database CNPG, OpenTelemetryCollector,
ClusterIssuer, ExternalSecret…) ne soient créées.

## Opérateurs Kubernetes utilisés

| Composant         | Opérateur                                       | Installation          | Version |
|-------------------|-------------------------------------------------|-----------------------|---------|
| PostgreSQL        | CloudNativePG (`Cluster`, `Database`)           | HelmRelease           | `0.28.3` |
| RabbitMQ          | Cluster Operator + Messaging Topology           | Manifestes vendorisés | `v2.21.1` / `v1.19.3` |
| Redis             | OT-Container-Kit Redis Operator (`Redis`)       | HelmRelease           | `0.24.0` |
| TLS               | cert-manager (`ClusterIssuer`)                  | HelmRelease           | `v1.20.2` |
| Gateway API       | Traefik v3 (GatewayClass `traefik`)             | HelmRelease           | `41.0.0` |
| Observabilité     | OpenTelemetry Operator (`OpenTelemetryCollector`)| HelmRelease          | `0.117.0` |
| Secrets           | External Secrets Operator (`ExternalSecret`)    | HelmRelease           | `2.7.0` |
| CI/CD             | Tekton Operator (`TektonConfig`)                | Manifestes vendorisés | `v0.75.0` |

> **RabbitMQ & Tekton** : pas de chart Helm officiel maintenu. Les opérateurs sont vendorisés
> depuis les **manifestes de release officiels** (épinglés au tag) dans leur dossier de
> composant, puis pilotés par une CR (`RabbitmqCluster`, `TektonConfig`).

## Secrets — External Secrets Operator (ESO)

Les Secrets applicatifs ne sont **pas** rendus par les charts : chaque `HelmRelease` positionne
`externalSecret.enabled: true`, et un `ExternalSecret` produit un Secret de **même nom** consommé
via `envFrom.secretRef`. Deux sources interchangeables (mêmes Secrets cibles → **en inclure une
seule** dans l'overlay `instances`) :

- **`external-secrets/`** — Azure Key Vault via Workload Identity (`ClusterSecretStore`).
  Secrets à créer dans le coffre : `catalogdb`, `orderingdb`, `webhooksdb`, `identitydb`,
  `redis`, `eventbus`.
- **`external-secrets-cluster/`** — provider Kubernetes : lit les Secrets générés par les
  opérateurs (CNPG `eshop-pg-superuser`, RabbitMQ `eshop-rabbit-default-user`) et assemble les
  connection strings par templating. Aucun coffre externe requis.

### Chiffrement SOPS

Le fichier racine `.sops.yaml` chiffre les fichiers `*.azure.(yaml|yml|env)` avec la clé
`sops-key` d'Azure Key Vault. Les secrets restants sont en clair **pour la formation
uniquement** → en production, tout chiffrer (SOPS ou Sealed Secrets).

## Bootstrap

```bash
flux bootstrap github \
  --owner=<org> --repository=<repo> --branch=<branche> \
  --path=flux/clusters/formation --personal
```

`flux bootstrap` crée la source `GitRepository/flux-system` (racine du dépôt), utilisée comme
`sourceRef` par les Kustomizations et les HelmReleases (chemins `./helm/<app>`).

Vérifier :
```bash
flux get kustomizations -A
flux get helmreleases -A
```

## Accès

Faire pointer le DNS vers l'adresse externe du Gateway Traefik (`kubectl -n traefik get svc`) :
```
<IP-Gateway>  eshop.formation.ama.fr id.formation.ama.fr webhooks.formation.ama.fr
```
Idéalement un enregistrement wildcard `*.formation.ama.fr` → IP du Gateway.

## Documentation détaillée

- **TLS, Workload Identity & délégation DNS** (Let's Encrypt + Azure DNS via Managed Identity) :
  [docs/tls-workload-identity-dns.md](docs/tls-workload-identity-dns.md).
- **CI/CD Tekton** (build/push images + charts Helm vers Harbor, webhook GitHub) :
  [docs/tekton-cicd.md](docs/tekton-cicd.md).

## Points d'attention

- **Secrets sources ESO** : n'inclure qu'**un** des composants `external-secrets/` /
  `external-secrets-cluster/` dans l'overlay `instances` (ils produisent les mêmes cibles).
- **pgvector** : Catalog.API exécute `CREATE EXTENSION vector`. L'image CNPG par défaut ne
  l'inclut pas → renseigner une image embarquant pgvector dans
  `infrastructure/components/postgresql/cluster.yaml`.
- **Valeurs Azure à renseigner** : client-ids des Managed Identity et noms de coffre/zone DNS
  dans `infrastructure/formation/instances/patches/` et `clusterissuer-dns01.yaml`
  (placeholders `<FORMATION_...>`).
- **Versions** : charts Helm épinglés (cf. tableau) ; tag `gateway-api` épinglé dans
  `clusters/formation/sources.yaml` (`v1.2.1`).
- **Images applicatives** : pousser vers un registre (Harbor interne ou autre) et renseigner
  `image.repository/tag` dans les HelmReleases de `apps/components/<app>/`.
</content>
</invoke>
