# Traefik on one host for Authentik below /auth and the dashboard below
# /hermes, as production routes them; the entry point is that of
# tests/base-path/proxy.
FROM traefik
COPY --from=base-path-proxy traefik.yml /etc/traefik/traefik.yml
COPY dynamic.yml /etc/traefik/dynamic.yml
