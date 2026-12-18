# syntax=docker/dockerfile:1

FROM rust:1.89-slim-bookworm AS builder

WORKDIR /app

RUN apt-get update \
    && apt-get install -y --no-install-recommends pkg-config libssl-dev \
    && rm -rf /var/lib/apt/lists/*

COPY backend/Cargo.toml backend/Cargo.lock* ./backend/
COPY backend/migrations ./backend/migrations
COPY backend/src ./backend/src

RUN cargo build --release --manifest-path backend/Cargo.toml --bin bumpoelec-backend

FROM debian:bookworm-slim AS runtime

RUN apt-get update \
    && apt-get install -y --no-install-recommends ca-certificates \
    && rm -rf /var/lib/apt/lists/* \
    && useradd --system --create-home --uid 10001 bumpoelec

COPY --from=builder /app/backend/target/release/bumpoelec-backend /usr/local/bin/bumpoelec-backend

USER bumpoelec

EXPOSE 8080

ENV HOST=0.0.0.0
ENV PORT=8080

ENTRYPOINT ["/usr/local/bin/bumpoelec-backend"]
