# Exposition HTTPS d'eShop : Workload Identity, délégation DNS et certificats

Ce document décrit la chaîne complète permettant d'exposer eShop en HTTPS sur
`*.formation.ama.fr` avec des certificats **Let's Encrypt** émis automatiquement par
**cert-manager**, en s'authentifiant à **Azure DNS** via une **Managed Identity** (sans
secret) — le tout de façon **agnostique** (OIDC fédéré, pas d'IMDS Azure).

## Vue d'ensemble

```
Navigateur ──► Gateway (Traefik, *.formation.ama.fr) ──► WebApp / Identity / WebhookClient
                   ▲
                   │ certificat TLS (eshop-gateway-tls)
              cert-manager ──(DNS-01)──► Azure DNS  (zone formation.ama.fr déléguée par GoDaddy)
                   ▲
                   │ token AAD sans secret
        Managed Identity user-assigned ◄── federated credential ◄── OIDC issuer du cluster k3s
```

Trois briques à configurer, traitées dans les trois sections ci-dessous :

1. **Managed Identity & Workload Identity (OIDC)** — comment cert-manager obtient un token Azure sans secret.
2. **Délégation DNS** — comment `formation.ama.fr` est confié à Azure DNS depuis GoDaddy.
3. **Certificats** — les `ClusterIssuer` Let's Encrypt et le branchement sur le Gateway.

### Ce qui est géré par GitOps (Flux) vs hors dépôt

| Élément | Géré par Flux ? | Emplacement |
|---|---|---|
| Webhook Azure Workload Identity | ✅ | [operators/workload-identity-webhook.yaml](../infrastructure/base/operators/workload-identity-webhook.yaml) |
| Annotation/label cert-manager (SA + pod) | ✅ | [operators/cert-manager.yaml](../infrastructure/base/operators/cert-manager.yaml) |
| `ClusterIssuer` Let's Encrypt (HTTP-01 / DNS-01) | ✅ | [cert-manager/](../infrastructure/base/cert-manager/) |
| Gateway + listener TLS | ✅ | [gateway/gateway.yaml](../infrastructure/base/gateway/gateway.yaml) |
| Flags kube-apiserver (issuer OIDC) | ❌ control-plane | nœuds k3s |
| Publication des documents OIDC (discovery + JWKS) | ❌ infra externe | hébergement HTTPS public |
| Managed Identity + federated credential + rôle DNS | ❌ infra Azure | `az` CLI / IaC |
| Délégation NS chez GoDaddy + records dans Azure DNS | ❌ DNS | GoDaddy / Azure DNS |

> Les valeurs à renseigner (placeholders `<...>`) : `clientID` de la MI (à 2 endroits),
> `tenantID`, `subscriptionID`, `resourceGroupName`, et l'URL de l'issuer OIDC.

---

## 1. Gestion de la Managed Identity & Workload Identity (OIDC)

Objectif : permettre au contrôleur cert-manager d'obtenir un token Entra ID **sans secret**,
via l'échange de token fédéré (OIDC). Sur AKS l'issuer OIDC est fourni automatiquement ; sur
un cluster **self-managed (k3s sur VMSS)** il faut le créer et le publier soi-même — c'est ce
qui rend le montage agnostique.

### 1.1. Créer la Managed Identity et le rôle DNS

```bash
# Managed Identity user-assigned dédiée à cert-manager
az identity create -g <RG> -n cert-manager-eshop
#   → noter : clientId  (= AZURE_MI_CLIENT_ID)  et  principalId

# Rôle "DNS Zone Contributor" limité à la zone formation.ama.fr (moindre privilège)
az role assignment create \
  --assignee <principalId> \
  --role "DNS Zone Contributor" \
  --scope /subscriptions/<SUB>/resourceGroups/<RG>/providers/Microsoft.Network/dnszones/formation.ama.fr
```

### 1.2. Exposer l'OIDC issuer du cluster k3s

Sur **k3s**, l'API server est embarqué dans le process `k3s server` (pas un static pod). On
configure ses flags via `/etc/rancher/k3s/config.yaml`, sur **chaque nœud server** :

```yaml
kube-apiserver-arg:
  # Émetteur OIDC public (issuer des NOUVEAUX tokens — doit être en 1er)
  - "service-account-issuer=https://eshopoidc.blob.core.windows.net/oidc/"
  # On conserve l'issuer interne pour ne pas invalider les tokens existants
  - "service-account-issuer=https://kubernetes.default.svc.cluster.local"
  # (optionnel) annonce le JWKS externe dans la discovery servie par l'apiserver
  - "service-account-jwks-uri=https://eshopoidc.blob.core.windows.net/oidc/openid/v1/jwks"
```

Puis appliquer :

```bash
sudo systemctl restart k3s     # répéter sur tous les nœuds server en HA (un par un)
```

> L'ordre des `service-account-issuer` compte : la **première** valeur devient le claim `iss`
> des nouveaux tokens ; les suivantes restent acceptées en validation. k3s gère déjà ses clés
> de signature SA — rien à fournir.

### 1.3. Publier les documents OIDC sur une URL HTTPS publique

Entra ID doit pouvoir lire **sans authentification** la discovery et le JWKS. k3s les sert
déjà ; il suffit de les copier vers l'hébergement public (ex. Azure Blob static website) :

```bash
kubectl get --raw /.well-known/openid-configuration > openid-configuration.json
kubectl get --raw /openid/v1/jwks                    > jwks.json

# Upload aux chemins EXACTS attendus sous l'issuer :
#   <issuer>/.well-known/openid-configuration
#   <issuer>/openid/v1/jwks
az storage blob upload -c '$web' -f openid-configuration.json -n .well-known/openid-configuration ...
az storage blob upload -c '$web' -f jwks.json                -n openid/v1/jwks ...
```

Le champ `issuer` du `openid-configuration.json` **doit être exactement** l'URL publique
choisie (slash final inclus si présent).

### 1.4. Créer la federated credential

```bash
az identity federated-credential create \
  --identity-name cert-manager-eshop -g <RG> \
  --name cert-manager-eshop-fed \
  --issuer  "https://eshopoidc.blob.core.windows.net/oidc/" \
  --subject system:serviceaccount:cert-manager:cert-manager \
  --audience api://AzureADTokenExchange
```

⚠️ **Égalité stricte** exigée entre ces trois URLs (attention au slash final) :
`service-account-issuer` (§1.2) = champ `issuer` publié (§1.3) = `--issuer` de la federated
credential (§1.4).

### 1.5. Le webhook et cert-manager (déjà dans Flux)

- Le **webhook Azure Workload Identity** est déployé par Flux :
  [operators/workload-identity-webhook.yaml](../infrastructure/base/operators/workload-identity-webhook.yaml)
  (chart épinglé `1.6.0`, namespace `azure-workload-identity-system`). Renseigner
  `azureTenantID`.
- Le contrôleur **cert-manager** est déjà annoté/labellisé pour déclencher l'injection du
  token, dans [operators/cert-manager.yaml](../infrastructure/base/operators/cert-manager.yaml) :
  ```yaml
  serviceAccount:
    annotations:
      azure.workload.identity/client-id: "<AZURE_MI_CLIENT_ID>"
  podLabels:
    azure.workload.identity/use: "true"
  ```

> Le `clientID` de la MI doit être identique ici **et** dans le solver DNS-01 (§3).

---

## 2. Gestion de la délégation DNS (GoDaddy → Azure DNS)

`ama.fr` est géré chez **GoDaddy**. On délègue uniquement le sous-domaine `formation.ama.fr`
à **Azure DNS** (délégation NS standard) — le reste de `ama.fr` reste chez GoDaddy. Cela
permet à cert-manager d'écrire les enregistrements de challenge dans Azure **sans accès au
compte GoDaddy**.

### 2.1. Créer la zone Azure DNS

```bash
az network dns zone create -g <RG> -n formation.ama.fr
az network dns zone show   -g <RG> -n formation.ama.fr --query nameServers -o tsv
```
Exemple de NS retournés :
```
ns1-08.azure-dns.com.
ns2-08.azure-dns.net.
ns3-08.azure-dns.org.
ns4-08.azure-dns.info.
```

### 2.2. Déléguer depuis GoDaddy

Dans la gestion DNS de **`ama.fr`**, ajouter **4 enregistrements NS** (un par serveur Azure),
tous avec le même host :

| Type | Name / Host | Value (Points to)      | TTL |
|------|-------------|------------------------|-----|
| NS   | `formation` | `ns1-08.azure-dns.com` | 1 h |
| NS   | `formation` | `ns2-08.azure-dns.net` | 1 h |
| NS   | `formation` | `ns3-08.azure-dns.org` | 1 h |
| NS   | `formation` | `ns4-08.azure-dns.info`| 1 h |

⚠️ Points d'attention :
- Host = **`formation`** seulement (GoDaddy complète en `formation.ama.fr`), pas le FQDN complet.
- Saisir les NS **sans** point final chez GoDaddy.
- Ne créer **aucun** autre enregistrement `formation.*` chez GoDaddy une fois délégué.

### 2.3. Créer les records applicatifs dans Azure DNS

Pointant vers l'IP publique du LoadBalancer Traefik (`kubectl -n traefik get svc traefik`) :

```bash
# wildcard (couvre eshop, id, webhooks — cohérent avec le listener *.formation.ama.fr)
az network dns record-set a add-record -g <RG> -z formation.ama.fr -n '*' -a <IP_LB_TRAEFIK>
# ou un par un : -n eshop  /  -n id  /  -n webhooks
```

### 2.4. Vérifier la délégation

```bash
dig NS  formation.ama.fr       +short   # → les 4 NS Azure
dig     eshop.formation.ama.fr +short   # → IP du LB Traefik
```

---

## 3. Gestion des certificats (cert-manager / Let's Encrypt)

Trois `ClusterIssuer` cohabitent dans [infrastructure/base/cert-manager/](../infrastructure/base/cert-manager/) :

| Issuer | Fichier | Usage |
|---|---|---|
| `eshop-selfsigned` | [cluster-issuer.yaml](../infrastructure/base/cert-manager/cluster-issuer.yaml) | Démo / fallback (cert auto-signé, avertissement navigateur) |
| `letsencrypt-http01` | [clusterissuer-letsencrypt-http01.yaml](../infrastructure/base/cert-manager/clusterissuer-letsencrypt-http01.yaml) | Challenge HTTP-01 via Gateway API |
| `letsencrypt-dns01` | [clusterissuer-letsencrypt-dns01.yaml](../infrastructure/base/cert-manager/clusterissuer-letsencrypt-dns01.yaml) | Challenge DNS-01 via Azure DNS (Workload Identity) |

### 3.1. HTTP-01 vs DNS-01 — lequel choisir ?

| Critère | HTTP-01 | DNS-01 |
|---|---|---|
| Certificats **wildcard** (`*.formation.ama.fr`) | ❌ impossible | ✅ |
| Exposition publique requise | Gateway joignable sur :80 | aucune |
| Mécanisme | HTTPRoute temporaire sur le Gateway | TXT `_acme-challenge.*` dans Azure DNS |

➡️ **Notre Gateway utilise un listener wildcard `*.formation.ama.fr` → `letsencrypt-dns01`
est obligatoire.** HTTP-01 reste disponible en fallback si l'on bascule un jour vers des
hostnames explicites.

### 3.2. Solver DNS-01 (Workload Identity, sans secret)

Dans [clusterissuer-letsencrypt-dns01.yaml](../infrastructure/base/cert-manager/clusterissuer-letsencrypt-dns01.yaml) :

```yaml
solvers:
  - dns01:
      azureDNS:
        managedIdentity:
          clientID: <AZURE_MI_CLIENT_ID>          # = celui de operators/cert-manager.yaml
        subscriptionID: <AZURE_SUBSCRIPTION_ID>
        resourceGroupName: <RG_DE_LA_ZONE_DNS>
        hostedZoneName: formation.ama.fr
        environment: AzurePublicCloud
```
Le `tenantID` et le token fédéré sont injectés dans le pod par le webhook (pas de secret,
pas de `clientSecretSecretRef`).

### 3.3. Brancher le Gateway sur l'issuer

Une fois la MI/OIDC/DNS opérationnels, changer l'annotation dans
[gateway/gateway.yaml](../infrastructure/base/gateway/gateway.yaml) :

```yaml
metadata:
  annotations:
    cert-manager.io/cluster-issuer: letsencrypt-dns01   # au lieu de eshop-selfsigned
```
cert-manager émet alors le certificat wildcard et le stocke dans le secret
`eshop-gateway-tls` référencé par le listener HTTPS.

### 3.4. Astuce formation : staging Let's Encrypt

Pour éviter les **rate limits** de Let's Encrypt (5 certs/semaine/domaine) pendant les essais,
basculer temporairement le `server` ACME des issuers sur le staging :
```yaml
server: https://acme-staging-v02.api.letsencrypt.org/directory
```
(certificats non fiables par les navigateurs, mais sans limite de débit).

---

## Checklist de bout en bout

1. [ ] MI `cert-manager-eshop` créée + rôle *DNS Zone Contributor* sur `formation.ama.fr` (§1.1)
2. [ ] k3s : `service-account-issuer` = URL OIDC publique, redémarrage (§1.2)
3. [ ] Documents OIDC publiés sur l'URL publique, `issuer` cohérent (§1.3)
4. [ ] Federated credential créée (issuer + subject + audience) (§1.4)
5. [ ] `azureTenantID` (webhook) et `clientID` (cert-manager + issuer DNS-01) renseignés (§1.5, §3.2)
6. [ ] Zone Azure DNS créée et déléguée depuis GoDaddy ; records A vers le LB (§2)
7. [ ] Gateway basculé sur `letsencrypt-dns01` (§3.3)

### Vérification finale

```bash
# Token Workload Identity injecté dans le pod cert-manager ?
kubectl -n cert-manager exec deploy/cert-manager -- printenv | grep AZURE_

# Émission du certificat
kubectl -n eshop get certificate,certificaterequest,order,challenge
kubectl -n eshop describe certificate eshop-gateway-tls

# TLS servi par le Gateway
curl -v https://eshop.formation.ama.fr 2>&1 | grep -Ei 'subject|issuer|SSL'
```

> Sécurité : les secrets applicatifs sont en clair **pour la formation**. En production,
> chiffrer avec SOPS / Sealed Secrets. La Workload Identity, elle, ne stocke **aucun** secret.
