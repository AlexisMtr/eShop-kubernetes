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
  default = "localhost:5000/"
}

variable "TAG" {
  default = "20260627"
}

variable "TAG_LATEST" {
  default = true
}

# Zero Trust settings
variable "_WINDOWS_ZEROTRUST_CERTS_FOLDER" {
}
variable "_LINUX_ZEROTRUST_CERTS_FOLDER" {
}
variable "_ZEROTRUST_CERT_NAME" {
  default = "nscacert_combined.pem"
}

function tags {
  params = [name]
  result = concat(
    ["${name}:${TAG}", "${trimsuffix(REGISTRY, "/")}/${name}:${TAG}"],
    TAG_LATEST ? ["${trimsuffix(REGISTRY, "/")}/${name}:latest"] : []
  )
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

target "_zerotrust-certs" {
  context    = equal("windows", split("/", BAKE_LOCAL_PLATFORM)[0]) ? "${_WINDOWS_ZEROTRUST_CERTS_FOLDER}" : "${_LINUX_ZEROTRUST_CERTS_FOLDER}"
  dockerfile-inline = <<EOF
FROM mcr.microsoft.com/dotnet/sdk:9.0
COPY ${_ZEROTRUST_CERT_NAME} /usr/local/share/ca-certificates/zerotrust.crt
RUN update-ca-certificates
EOF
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
    "mobile-bff",
  ]
}

group "zerotrust" {
  targets = [
    "catalog-api",
    "basket-api",
    "identity-api_zerotrust",
    "ordering-api",
    "order-processor",
    "payment-processor",
    "webhooks-api",
    "webhook-client",
    "webapp",
    "mobile-bff",
  ]
}

target "catalog-api" {
  inherits   = ["_common"]
  dockerfile = "src/Catalog.API/Dockerfile"
  tags       = tags("catalog-api")
}

target "basket-api" {
  inherits   = ["_common"]
  dockerfile = "src/Basket.API/Dockerfile"
  tags       = tags("basket-api")
}

target "identity-api" {
  inherits   = ["_common"]
  dockerfile = "src/Identity.API/Dockerfile"
  tags       = tags("identity-api")
}

target "ordering-api" {
  inherits   = ["_common"]
  dockerfile = "src/Ordering.API/Dockerfile"
  tags       = tags("ordering-api")
}

target "order-processor" {
  inherits   = ["_common"]
  dockerfile = "src/OrderProcessor/Dockerfile"
  tags       = tags("order-processor")
}

target "payment-processor" {
  inherits   = ["_common"]
  dockerfile = "src/PaymentProcessor/Dockerfile"
  tags       = tags("payment-processor")
}

target "webhooks-api" {
  inherits   = ["_common"]
  dockerfile = "src/Webhooks.API/Dockerfile"
  tags       = tags("webhooks-api")
}

target "webhook-client" {
  inherits   = ["_common"]
  dockerfile = "src/WebhookClient/Dockerfile"
  tags       = tags("webhook-client")
}

target "webapp" {
  inherits   = ["_common"]
  dockerfile = "src/WebApp/Dockerfile"
  tags       = tags("webapp")
}

target "mobile-bff" {
  inherits   = ["_common"]
  dockerfile = "src/Mobile.Bff.Shopping/Dockerfile"
  tags       = tags("mobile-bff")
}

target "identity-api_zerotrust" {
  inherits   = ["identity-api"]
  contexts = {
    "mcr.microsoft.com/dotnet/sdk:9.0" = "target:_zerotrust-certs"
  }
}