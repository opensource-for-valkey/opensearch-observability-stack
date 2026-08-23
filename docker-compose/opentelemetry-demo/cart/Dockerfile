# Copyright OpenSearch Contributors
# SPDX-License-Identifier: Apache-2.0

# Build the Cart service from the exact OpenTelemetry Demo 2.2.0 commit so the
# local wording fix remains reproducible even if the upstream tag moves.
FROM --platform=$BUILDPLATFORM mcr.microsoft.com/dotnet/sdk:10.0 AS builder

ARG TARGETARCH
ARG OTEL_DEMO_COMMIT=b74a7bc7bbe66099c61951f42b24dab8b6f02d18

RUN apt-get update \
    && apt-get install -y --no-install-recommends ca-certificates git \
    && rm -rf /var/lib/apt/lists/*

RUN git init /upstream \
    && git -C /upstream remote add origin https://github.com/open-telemetry/opentelemetry-demo.git \
    && git -C /upstream fetch --depth 1 origin "${OTEL_DEMO_COMMIT}" \
    && git -C /upstream checkout --detach FETCH_HEAD

COPY valkey-wording.patch /tmp/valkey-wording.patch

RUN git -C /upstream apply --check /tmp/valkey-wording.patch \
    && git -C /upstream apply /tmp/valkey-wording.patch \
    && ! grep -Fq "Wasn't able to connect to redis" \
        /upstream/src/cart/src/cartstore/ValkeyCartStore.cs \
    && ! grep -Fq '"Connecting to Valkey: {connectionString}"' \
        /upstream/src/cart/src/cartstore/ValkeyCartStore.cs \
    && grep -Fq "Wasn't able to connect to Valkey endpoint(s)" \
        /upstream/src/cart/src/cartstore/ValkeyCartStore.cs \
    && grep -Fq "EndPoints.Select(FormatEndpoint)" \
        /upstream/src/cart/src/cartstore/ValkeyCartStore.cs

WORKDIR /usr/src/app/

RUN cp -a /upstream/src/cart/. ./ \
    && cp -a /upstream/pb ./pb

RUN dotnet restore ./src/cart.csproj -r "linux-musl-${TARGETARCH}"
RUN dotnet publish ./src/cart.csproj \
    -r "linux-musl-${TARGETARCH}" \
    --no-restore \
    -o /cart

FROM mcr.microsoft.com/dotnet/runtime-deps:10.0-alpine3.22

WORKDIR /usr/src/app/
COPY --from=builder /cart/ ./

ENV DOTNET_HOSTBUILDER__RELOADCONFIGONCHANGE=false

EXPOSE ${CART_PORT}
ENTRYPOINT ["./cart"]
