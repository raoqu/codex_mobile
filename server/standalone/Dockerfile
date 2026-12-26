FROM scratch
ARG TARGETARCH
COPY --chmod=0555 relay-${TARGETARCH} /relay
ENTRYPOINT ["/relay", "-listen", "127.0.0.1:8766", "-routes", "/routes.json"]
