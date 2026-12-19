# fpush (monal-im/fpush), the XEP-0357 app server used by Mintzo, built from source at a pinned commit.
# The upstream Dockerfile needs Nix; this one only needs Docker and works on x86_64 and arm64.
FROM rust:1-bookworm AS build
ARG FPUSH_REV=9c69814d60d22eb4c7fe6ce97f409b40ae1e61fc
RUN git clone https://github.com/monal-im/fpush /src \
    && git -C /src checkout "$FPUSH_REV"
WORKDIR /src
RUN cargo build --release --locked

FROM debian:bookworm-slim
RUN apt-get update \
    && apt-get install -y --no-install-recommends ca-certificates libssl3 \
    && rm -rf /var/lib/apt/lists/* \
    && useradd --system --uid 10001 --no-create-home fpush
COPY --from=build /src/target/release/fpush /usr/local/bin/fpush
USER fpush
ENV RUST_LOG=info
ENTRYPOINT ["/usr/local/bin/fpush"]
CMD ["/config/settings.json"]
