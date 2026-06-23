# Build de toutes les images eShop en une commande, en parallèle :
#
#   docker buildx bake                      # construit tout (groupe "default")
#   docker buildx bake catalog-api          # une seule cible
#   docker buildx bake --push               # build + push vers le registre
#   TAG=1.0.0 REGISTRY=monacr.azurecr.io docker buildx bake
#
# Le contexte de build est la racine du dépôt (les services partagent
# Directory.Packages.props et des projets communs).

variable "REGISTRY" {
  default = "eshop"
}

variable "TAG" {
  default = "latest"
}

# Réglages communs hérités par chaque cible.
target "_common" {
  context = "."
  args = {
    BUILD_CONFIGURATION = "Release"
  }
  # Décommenter pour produire des images multi-arch (nécessite QEMU/buildx) :
  # platforms = ["linux/amd64", "linux/arm64"]
}

group "default" {
  targets = [
    "catalog-api",
    "basket-api",
    "identity-api",
    "ordering-api",
    "order-processor",
    "payment-processor",
    "webhooks-api",
    "webhook-client",
    "webapp",
    "mobile-bff-shopping",
  ]
}

target "catalog-api" {
  inherits   = ["_common"]
  dockerfile = "src/Catalog.API/Dockerfile"
  tags       = ["${REGISTRY}/catalog-api:${TAG}"]
}

target "basket-api" {
  inherits   = ["_common"]
  dockerfile = "src/Basket.API/Dockerfile"
  tags       = ["${REGISTRY}/basket-api:${TAG}"]
}

target "identity-api" {
  inherits   = ["_common"]
  dockerfile = "src/Identity.API/Dockerfile"
  tags       = ["${REGISTRY}/identity-api:${TAG}"]
}

target "ordering-api" {
  inherits   = ["_common"]
  dockerfile = "src/Ordering.API/Dockerfile"
  tags       = ["${REGISTRY}/ordering-api:${TAG}"]
}

target "order-processor" {
  inherits   = ["_common"]
  dockerfile = "src/OrderProcessor/Dockerfile"
  tags       = ["${REGISTRY}/order-processor:${TAG}"]
}

target "payment-processor" {
  inherits   = ["_common"]
  dockerfile = "src/PaymentProcessor/Dockerfile"
  tags       = ["${REGISTRY}/payment-processor:${TAG}"]
}

target "webhooks-api" {
  inherits   = ["_common"]
  dockerfile = "src/Webhooks.API/Dockerfile"
  tags       = ["${REGISTRY}/webhooks-api:${TAG}"]
}

target "webhook-client" {
  inherits   = ["_common"]
  dockerfile = "src/WebhookClient/Dockerfile"
  tags       = ["${REGISTRY}/webhook-client:${TAG}"]
}

target "webapp" {
  inherits   = ["_common"]
  dockerfile = "src/WebApp/Dockerfile"
  tags       = ["${REGISTRY}/webapp:${TAG}"]
}

target "mobile-bff-shopping" {
  inherits   = ["_common"]
  dockerfile = "src/Mobile.Bff.Shopping/Dockerfile"
  tags       = ["${REGISTRY}/mobile-bff-shopping:${TAG}"]
}
