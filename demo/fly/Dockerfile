# The public demo: Loopyard built for Linux, with the made-up work of
# demo/seed.py and the scripted stand-in for `claude` (demo/claude). It calls
# no model and holds no token. Built from the repository root:
#   fly deploy -c demo/fly/fly.toml --dockerfile demo/fly/Dockerfile -a ly-b4d37f37dcd9bd390d
# (that app is the one App Review is given; the toml names the generic one).
ARG ELIXIR_VERSION=1.20.2
ARG OTP_VERSION=29.0.3
ARG DEBIAN_VERSION=trixie-20260713-slim

FROM docker.io/hexpm/elixir:${ELIXIR_VERSION}-erlang-${OTP_VERSION}-debian-${DEBIAN_VERSION} AS builder
RUN apt-get update -y && apt-get install -y build-essential git ca-certificates patchelf curl && rm -rf /var/lib/apt/lists/*
WORKDIR /app
ENV MIX_ENV=prod
RUN mix local.hex --force && mix local.rebar --force
COPY . .
# Fetched by curl, as Erlang's TLS turns GitHub's certificate chain away.
RUN mkdir -p _build && curl -fsSL -o _build/tailwind-linux-x64-3.4.3 \
  https://github.com/tailwindlabs/tailwindcss/releases/download/v3.4.3/tailwindcss-linux-x64 \
  && chmod +x _build/tailwind-linux-x64-3.4.3
RUN mix setup && mix package && cp dist/loopyard-* /loopyard && /loopyard version

FROM docker.io/debian:${DEBIAN_VERSION}
RUN apt-get update -y && apt-get install -y python3 socat procps libstdc++6 openssl libncurses6 locales ca-certificates iptables \
  && rm -rf /var/lib/apt/lists/* && sed -i '/en_US.UTF-8/s/^# //g' /etc/locale.gen && locale-gen
ENV LANG=en_US.UTF-8 LC_ALL=en_US.UTF-8 TERM=xterm
# Loopyard and everything in it runs as this user (start.sh), never as root.
RUN useradd --create-home --shell /usr/sbin/nologin demo
COPY --from=builder /loopyard /usr/local/bin/loopyard
COPY demo /opt/demo
COPY demo/fly/start.sh /start.sh
CMD ["/bin/sh", "/start.sh"]
