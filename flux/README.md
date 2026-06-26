# Déploiement GitOps eShop avec FluxCD

Déploiement de eShop selon les principes GitOps : l'état désiré du cluster est
décrit dans ce dépôt et réconcilié en continu par FluxCD.

## Arborescence

Structure **base + overlays** par environnement, **une ressource Kubernetes par fichier**.

```
flux/
├── clusters/
│   ├── dev/                          # Point d'entrée du cluster dev
│   │   ├── sources.yaml              # GitRepository gateway-api (CRDs Gateway API)
│   │   ├── infrastructure.yaml       # Kustomizations Flux (voir ordonnancement)
│   │   └── apps.yaml                 # Kustomization Flux apps -> ./flux/apps/dev
│   └── prd/                          # idem pour prd
├── infrastructure/
│   ├── base/
│   │   ├── operators/                # Opérateurs via HelmRelease (versions épinglées)
│   │   │   ├── cert-manager.yaml
│   │   │   ├── cloudnative-pg.yaml
│   │   │   ├── redis-operator.yaml
│   │   │   └── traefik.yaml
│   │   ├── rabbitmq-operators/       # Opérateurs RabbitMQ : manifestes officiels VENDORISÉS (cf. son README)
│   │   ├── namespaces/               # eshop.yaml
│   │   ├── cert-manager/             # cluster-issuer.yaml
│   │   ├── postgresql/               # secret, cluster, database-<db> (×4)
│   │   ├── rabbitmq/                 # cluster, secret, user, permission
│   │   ├── redis/                    # instance
│   │   └── gateway/                  # gateway
│   ├── dev/                          # overlay : agrège les composants base/ pour dev
│   └── prd/                          # overlay : agrège les composants base/ pour prd
└── apps/
    ├── base/                         # 1 dossier par application (helmrelease.yaml + kustomization.yaml)
    │   ├── catalog-api/ … (10 applications)
    ├── dev/                          # overlay : référence ../base/<app>
    └── prd/
```

## Ordonnancement (dépendances Flux)

```
gateway-api-crds → operators → rabbitmq-operators → infrastructure (instances) → apps
```
Chaque couche attend que la précédente soit saine (`wait: true`, `dependsOn`).

## Opérateurs Kubernetes utilisés

| Composant   | Opérateur                                   | Installation            | Version |
|-------------|---------------------------------------------|-------------------------|---------|
| PostgreSQL  | CloudNativePG (`Cluster`, `Database`)       | HelmRelease             | `0.28.3` |
| RabbitMQ    | Cluster Operator + Messaging Topology       | Manifestes vendorisés   | `v2.21.1` / `v1.19.3` |
| Redis       | OT-Container-Kit Redis Operator (`Redis`)   | HelmRelease             | `0.24.0` |
| TLS         | cert-manager (`ClusterIssuer`)              | HelmRelease             | `v1.20.2` |
| Gateway API | Traefik v3 (GatewayClass `traefik`)         | HelmRelease             | `41.0.0` |

> **RabbitMQ** : on n'utilise pas le chart Bitnami (catalogue déprécié en 2025). Les
> opérateurs sont installés depuis les **manifestes de release officiels**, référencés
> **par URL épinglée au tag** dans `infrastructure/base/rabbitmq-operators/` (vendoring
> local possible en alternative) — voir le README de ce dossier.

## Bootstrap

```bash
# Cluster dev (remplacer par clusters/prd pour la prod)
flux bootstrap github \
  --owner=<org> --repository=<repo> --branch=<branche> \
  --path=flux/clusters/dev --personal
```

`flux bootstrap` crée la source `GitRepository/flux-system` (racine du dépôt), utilisée
comme `sourceRef` par les Kustomizations et les HelmReleases (chemins `./helm/<app>`).

Vérifier :
```bash
flux get kustomizations -A
flux get helmreleases -A
```

## Accès

Faire pointer le DNS vers l'adresse externe du Gateway Traefik
(`kubectl -n traefik get svc`) :
```
<IP-Gateway>  eshop.formation.ama.fr id.formation.ama.fr webhooks.formation.ama.fr
```
Idéalement un enregistrement wildcard `*.formation.ama.fr` → IP du Gateway (couvre les trois).

## TLS, Workload Identity & délégation DNS

Pour l'exposition HTTPS avec certificats Let's Encrypt (cert-manager + Azure DNS via Managed
Identity sans secret, et délégation du sous-domaine depuis GoDaddy), voir la documentation
dédiée : [docs/tls-workload-identity-dns.md](docs/tls-workload-identity-dns.md).

## Points d'attention

- **RabbitMQ par URL distante** : `infrastructure/base/rabbitmq-operators/` référence les
  manifestes de release officiels via leur URL, épinglée au tag (v2.21.1 / v1.19.3). C'est
  **moins reproductible** qu'une source figée et le `kustomize-controller` de Flux doit
  autoriser les ressources distantes ; vendoring local possible en alternative (voir le
  README du dossier).
- **pgvector** : Catalog.API exécute `CREATE EXTENSION vector`. L'image CNPG par défaut ne
  l'inclut pas → renseigner `imageName` (image CNPG embarquant pgvector) dans
  `infrastructure/base/postgresql/cluster.yaml`.
- **Secrets en clair** : mots de passe en clair pour la formation → chiffrer avec **SOPS**
  (intégration native Flux) ou **Sealed Secrets** en production.
- **Versions** : charts Helm épinglés (cf. tableau) ; tag `gateway-api` épinglé dans
  `clusters/<env>/sources.yaml` (`v1.2.1`, à ajuster).
- **Images applicatives** : pousser vers un registre et renseigner `image.repository/tag`
  dans les HelmReleases de `apps/base/<app>/`.
