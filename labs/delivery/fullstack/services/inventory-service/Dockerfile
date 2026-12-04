# syntax=docker/dockerfile:1.7
FROM rust:1.97-bookworm AS build
RUN apt-get update \
    && apt-get install -y --no-install-recommends cmake perl clang \
    && rm -rf /var/lib/apt/lists/*
WORKDIR /src
COPY Cargo.toml Cargo.lock ./
COPY src ./src
RUN cargo build --release --locked \
    && cp target/release/inventory-service /tmp/inventory-service

FROM gcr.io/distroless/cc-debian12:nonroot
COPY --from=build /tmp/inventory-service /inventory-service
USER 65532:65532
EXPOSE 8080
ENTRYPOINT ["/inventory-service"]
