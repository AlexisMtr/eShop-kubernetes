# Build depuis la racine du dépôt :
#   docker build -t eshop/webapp -f src/WebApp/Dockerfile .

# ---- Build ----
FROM mcr.microsoft.com/dotnet/sdk:9.0 AS build
ARG BUILD_CONFIGURATION=Release
WORKDIR /src

COPY ["Directory.Build.props", "Directory.Packages.props", "global.json", "./"]

COPY ["src/WebApp/WebApp.csproj", "src/WebApp/"]
COPY ["src/WebAppComponents/WebAppComponents.csproj", "src/WebAppComponents/"]
COPY ["src/EventBusRabbitMQ/EventBusRabbitMQ.csproj", "src/EventBusRabbitMQ/"]
COPY ["src/EventBus/EventBus.csproj", "src/EventBus/"]
COPY ["src/eShop.ServiceDefaults/eShop.ServiceDefaults.csproj", "src/eShop.ServiceDefaults/"]
RUN dotnet restore "src/WebApp/WebApp.csproj"

# Code source : fermeture de dépendances uniquement (cache plus fin)
COPY src/eShop.ServiceDefaults/ src/eShop.ServiceDefaults/
COPY src/EventBus/ src/EventBus/
COPY src/EventBusRabbitMQ/ src/EventBusRabbitMQ/
COPY src/WebAppComponents/ src/WebAppComponents/
COPY src/Shared/ src/Shared/
# Le WebApp génère son client gRPC à partir du proto de Basket.API
COPY src/Basket.API/Proto/ src/Basket.API/Proto/
COPY src/WebApp/ src/WebApp/
RUN dotnet publish "src/WebApp/WebApp.csproj"  --no-restore \
    -c $BUILD_CONFIGURATION -o /app/publish /p:UseAppHost=false

# ---- Runtime ----
FROM mcr.microsoft.com/dotnet/aspnet:9.0 AS final
WORKDIR /app
EXPOSE 8080
ENV ASPNETCORE_HTTP_PORTS=8080
COPY --from=build /app/publish .
ENTRYPOINT ["dotnet", "WebApp.dll"]
