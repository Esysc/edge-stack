# Dedicated Caddy for colibri: TLS + MFA portal for the UI, Bearer-only API.
FROM caddy:2-builder-alpine AS builder

RUN xcaddy build \
    --with github.com/greenpau/caddy-security

FROM caddy:2-alpine

# bash for the entrypoint, openssl for the MFA/JWT helpers, curl for health checks
RUN apk add --no-cache bash openssl curl jq

COPY --from=builder /usr/bin/caddy /usr/bin/caddy
COPY entrypoint.sh /usr/local/bin/entrypoint.sh
RUN chmod +x /usr/local/bin/entrypoint.sh

EXPOSE 80 443

ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
