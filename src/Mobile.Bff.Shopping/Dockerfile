# Build depuis la racine du dépôt :
#   docker build -t eshop/mobile-bff-shopping -f src/Mobile.Bff.Shopping/Dockerfile .

# ---- Build ----
FROM mcr.microsoft.com/dotnet/sdk:9.0 AS build
ARG BUILD_CONFIGURATION=Release
WORKDIR /src

COPY ["Directory.Build.props", "Directory.Packages.props", "global.json", "./"]

COPY ["src/Mobile.Bff.Shopping/Mobile.Bff.Shopping.csproj", "src/Mobile.Bff.Shopping/"]
COPY ["src/eShop.ServiceDefaults/eShop.ServiceDefaults.csproj", "src/eShop.ServiceDefaults/"]
RUN dotnet restore "src/Mobile.Bff.Shopping/Mobile.Bff.Shopping.csproj"

# Code source : fermeture de dépendances uniquement (cache plus fin)
COPY src/eShop.ServiceDefaults/ src/eShop.ServiceDefaults/
COPY src/Mobile.Bff.Shopping/ src/Mobile.Bff.Shopping/
RUN dotnet publish "src/Mobile.Bff.Shopping/Mobile.Bff.Shopping.csproj" --no-restore \
    -c $BUILD_CONFIGURATION -o /app/publish /p:UseAppHost=false

# ---- Runtime ----
FROM mcr.microsoft.com/dotnet/aspnet:9.0 AS final
WORKDIR /app
EXPOSE 8080
ENV ASPNETCORE_HTTP_PORTS=8080
COPY --from=build /app/publish .
ENTRYPOINT ["dotnet", "Mobile.Bff.Shopping.dll"]
