# syntax=docker/dockerfile:1

# Matches the workstation host OS.
FROM ubuntu:26.04@sha256:a8417def3fc37c2d8cf513fe69ef871d415a45a27847779fae461c5047710edd

# Kept in sync with the host user so the bind-mounted home needs no chown.
ARG HOST_UID=1000
ARG HOST_GID=1000

# Pinned toolchain. Every version is a real upstream release asset; bump one arg
# at a time and rebuild with `./bin/devbox rebuild`. Each `# renovate:` line tells
# Renovate (renovate.json) where the ARG below it is released; keep it directly
# above its ARG.
# Git newer than Ubuntu's: agent commits credit their co-author through a
# config-based hook, which git reads from 2.54 on (docs/git.md).
# renovate: datasource=github-tags depName=git packageName=git/git
ARG GIT_VERSION=2.56.1
# renovate: datasource=github-releases depName=herdr packageName=herdrdev/herdr
ARG HERDR_VERSION=0.9.5
# renovate: datasource=github-releases depName=nvm packageName=nvm-sh/nvm
ARG NVM_VERSION=0.42.0
# NODE_VERSION is the default Node; NODE_MAINTENANCE_VERSION is the previous LTS,
# kept installed for `nvm use` until its end of life (renovate.json holds it on
# its major).
# renovate: datasource=node-version depName=node versioning=node
ARG NODE_VERSION=26.15.0
# renovate: datasource=node-version depName=node versioning=node
ARG NODE_MAINTENANCE_VERSION=24.24.0
# renovate: datasource=npm depName=pnpm
ARG PNPM_VERSION=12.29.0
# renovate: datasource=npm depName=corepack
ARG COREPACK_VERSION=0.37.0
# renovate: datasource=github-tags depName=rustup packageName=rust-lang/rustup
ARG RUSTUP_VERSION=1.29.3
# renovate: datasource=github-releases depName=rust packageName=rust-lang/rust
ARG RUST_VERSION=1.100.1
# renovate: datasource=ruby-version depName=ruby versioning=ruby
ARG RUBY_VERSION=4.0.10
# renovate: datasource=github-releases depName=gh packageName=cli/cli
ARG GH_VERSION=2.107.0
# renovate: datasource=github-releases depName=lazygit packageName=jesseduffield/lazygit
ARG LAZYGIT_VERSION=0.68.0
# renovate: datasource=github-releases depName=worktrunk packageName=max-sixty/worktrunk
ARG WORKTRUNK_VERSION=0.85.1
# renovate: datasource=github-releases depName=terraform packageName=hashicorp/terraform
ARG TERRAFORM_VERSION=1.17.3
# renovate: datasource=github-releases depName=shellcheck packageName=koalaman/shellcheck
ARG SHELLCHECK_VERSION=0.12.0
# Client only - the daemon lives on the host as the `dev` user (docs/docker.md).
# Keep DOCKER_CLI_VERSION equal to the host daemon's version; compose refuses to
# talk to an API newer than the server it reaches. Renovate therefore opens this
# one only once approved on its Dependency Dashboard.
# renovate: datasource=github-tags depName=docker-cli packageName=docker/cli
ARG DOCKER_CLI_VERSION=29.9.0
# renovate: datasource=github-releases depName=docker-compose packageName=docker/compose
ARG DOCKER_COMPOSE_VERSION=5.8.1
# renovate: datasource=github-releases depName=docker-buildx packageName=docker/buildx
ARG DOCKER_BUILDX_VERSION=0.39.1

ENV DEBIAN_FRONTEND=noninteractive

# `apt-get` only, never `apt`: `apt` has no stable CLI interface and warns on
# every scripted call. `starship` comes from the Ubuntu archive, the same source
# the workstation's own shell setup uses. The `lib*-dev`/`zlib1g-dev` headers are
# what Ruby's build needs for openssl, psych, fiddle, bigdecimal and zlib; they
# stay at runtime because native gems build against the same libraries.
# `libcurl4-openssl-dev`, `libexpat1-dev` and `libpcre2-dev` are git's (HTTPS
# remotes, push over HTTP, `grep -P`), built from source below.
# `bash-completion` is the TAB framework itself: without it the per-command files
# git, gh and docker-ce-cli ship are never loaded. Ubuntu's skeleton ~/.bashrc
# and the package's /etc/profile.d script source it in interactive shells.
RUN apt-get update \
  && apt-get install -y --no-install-recommends \
    bash-completion \
    build-essential \
    ca-certificates \
    curl \
    fd-find \
    file \
    git \
    git-lfs \
    gnupg \
    iproute2 \
    iputils-ping \
    jq \
    less \
    libcurl4-openssl-dev \
    libexpat1-dev \
    libffi-dev \
    libgmp-dev \
    libpcre2-dev \
    libssl-dev \
    libyaml-dev \
    locales \
    nano \
    openssh-client \
    openssh-server \
    procps \
    python3 \
    python3-venv \
    ripgrep \
    rsync \
    socat \
    starship \
    tzdata \
    unzip \
    xz-utils \
    zip \
    zlib1g-dev \
  && rm -rf /var/lib/apt/lists/* \
  && ln -s "$(command -v fdfind)" /usr/local/bin/fd

# TZ is applied at runtime from the compose environment; the locale must exist in
# the image because a login shell cannot generate it unprivileged.
RUN sed -i 's/^# *\(en_US.UTF-8 UTF-8\)/\1/' /etc/locale.gen && locale-gen
ENV LANG=en_US.UTF-8 \
    LC_ALL=en_US.UTF-8

# Shared libraries Chrome needs to start, for the optional `agent-browser`
# browser-automation stack (`./bin/devbox skills`). The upstream installer's
# `--with-deps` path runs `apt-get` as root, which this container cannot do at
# runtime, so the libraries are baked in and only the ~180 MB Chrome build is
# downloaded into the bind-mounted home. This is the headless set: GTK, Vulkan
# and CJK fonts are deliberately omitted (~300 MB) - headed runs need
# `agent-browser install --with-deps` in an image rebuild.
RUN apt-get update \
  && apt-get install -y --no-install-recommends \
    fonts-freefont-ttf \
    fonts-noto-color-emoji \
    libasound2t64 \
    libatk-bridge2.0-0t64 \
    libatk1.0-0t64 \
    libatspi2.0-0t64 \
    libcairo2 \
    libcups2t64 \
    libdbus-1-3 \
    libdrm2 \
    libfontconfig1 \
    libfreetype6 \
    libgbm1 \
    libglib2.0-0t64 \
    libnspr4 \
    libnss3 \
    libpango-1.0-0 \
    libx11-6 \
    libx11-xcb1 \
    libxcb1 \
    libxcomposite1 \
    libxdamage1 \
    libxext6 \
    libxfixes3 \
    libxkbcommon0 \
    libxrandr2 \
    libxshmfence1 \
  && rm -rf /var/lib/apt/lists/*

# The base image ships an `ubuntu` user on UID 1000; reclaim the id first so
# `dev` can own it and match the host user of the bind mount.
RUN if getent passwd "${HOST_UID}" >/dev/null; then userdel -r "$(getent passwd "${HOST_UID}" | cut -d: -f1)" 2>/dev/null || true; fi \
  && if getent group "${HOST_GID}" >/dev/null; then groupdel "$(getent group "${HOST_GID}" | cut -d: -f1)" 2>/dev/null || true; fi \
  && groupadd -g "${HOST_GID}" dev \
  && useradd -m -u "${HOST_UID}" -g "${HOST_GID}" -s /bin/bash dev

# Pinned binaries land in /usr/local/bin, which is on the default *non-interactive*
# sshd PATH. That is load-bearing for herdr: it prefers a compatible binary already
# on the remote PATH and non-interactive runs fail rather than installing one.
#
# Every download is verified: against upstream's checksum file where it
# publishes one, else against the SHA-256 GitHub records for the release asset
# (herdr and shellcheck publish no checksum file; their release API carries the
# asset digest).
# The one exception is nvm's install.sh further down: upstream publishes neither
# a checksum file nor release assets for it, so its pinned tag over TLS is the
# contract - nvm itself then checks Node against nodejs.org's SHASUMS256.txt.
# The compose and buildx plugins' checksums.txt mark the name for binary mode
# (`*name`), hence the extra `sub()` those two awk filters carry and the others
# do not.
#
# No `op` here on purpose: the container holds no 1Password account. Secrets are
# rendered on the laptop and pushed in - see docs/secrets.md.
#
# The Docker CLI comes from Docker's apt repository, not the static tarball:
# download.docker.com publishes no checksum for the tarball, while apt checks
# every package against the repository's signed Release file. The key is
# fetched from the same host, so its fingerprint - the one Docker's install
# docs publish - is pinned here, and it must be the file's only primary key:
# signed-by trusts every key in the file, so a second key appended beside
# Docker's would sign a repository of its own. Anything else fails the build.
# /usr/bin/docker is on the non-interactive PATH like /usr/local/bin.
RUN set -eux; \
  . /etc/os-release; \
  install -m 0755 -d /etc/apt/keyrings; \
  curl -fsSL -o /etc/apt/keyrings/docker.asc https://download.docker.com/linux/ubuntu/gpg; \
  fprs="$(gpg --show-keys --with-colons /etc/apt/keyrings/docker.asc | awk -F: '$1 == "pub" { want = 1; next } want && $1 == "fpr" { print $10; want = 0 }')"; \
  test "${fprs}" = 9DC858229FC7DD38854AE2D88D81803C0EBFCD88; \
  echo "deb [arch=amd64 signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu ${VERSION_CODENAME} stable" \
    >/etc/apt/sources.list.d/docker.list; \
  apt-get update; \
  apt-get install -y --no-install-recommends "docker-ce-cli=5:${DOCKER_CLI_VERSION}-1~ubuntu.${VERSION_ID}~${VERSION_CODENAME}"; \
  rm -rf /var/lib/apt/lists/*

RUN set -eux; \
  tmp="$(mktemp -d)"; cd "$tmp"; \
  \
  curl -fsSL -o herdr "https://github.com/herdrdev/herdr/releases/download/v${HERDR_VERSION}/herdr-linux-x86_64"; \
  curl -fsSL -o herdr.json "https://api.github.com/repos/herdrdev/herdr/releases/tags/v${HERDR_VERSION}"; \
  jq -r '.assets[] | select(.name == "herdr-linux-x86_64") | .digest | select(startswith("sha256:")) | ltrimstr("sha256:") + "  herdr"' herdr.json | sha256sum -c -; \
  install -m 0755 herdr /usr/local/bin/herdr; \
  \
  curl -fsSL -o gh.deb "https://github.com/cli/cli/releases/download/v${GH_VERSION}/gh_${GH_VERSION}_linux_amd64.deb"; \
  curl -fsSL -o gh.sums "https://github.com/cli/cli/releases/download/v${GH_VERSION}/gh_${GH_VERSION}_checksums.txt"; \
  awk -v f="gh_${GH_VERSION}_linux_amd64.deb" '$2 == f { print $1 "  gh.deb" }' gh.sums | sha256sum -c -; \
  dpkg -i gh.deb; \
  \
  curl -fsSL -o lazygit.tar.gz "https://github.com/jesseduffield/lazygit/releases/download/v${LAZYGIT_VERSION}/lazygit_${LAZYGIT_VERSION}_linux_x86_64.tar.gz"; \
  curl -fsSL -o lazygit.sums "https://github.com/jesseduffield/lazygit/releases/download/v${LAZYGIT_VERSION}/checksums.txt"; \
  awk -v f="lazygit_${LAZYGIT_VERSION}_linux_x86_64.tar.gz" '$2 == f { print $1 "  lazygit.tar.gz" }' lazygit.sums | sha256sum -c -; \
  tar -xzf lazygit.tar.gz lazygit; \
  install -m 0755 lazygit /usr/local/bin/lazygit; \
  \
  curl -fsSL -o wt.tar.xz "https://github.com/max-sixty/worktrunk/releases/download/v${WORKTRUNK_VERSION}/worktrunk-x86_64-unknown-linux-musl.tar.xz"; \
  curl -fsSL -o wt.sha256 "https://github.com/max-sixty/worktrunk/releases/download/v${WORKTRUNK_VERSION}/worktrunk-x86_64-unknown-linux-musl.tar.xz.sha256"; \
  awk '{ print $1 "  wt.tar.xz" }' wt.sha256 | sha256sum -c -; \
  tar -xJf wt.tar.xz; \
  install -m 0755 "worktrunk-x86_64-unknown-linux-musl/wt" /usr/local/bin/wt; \
  install -m 0755 "worktrunk-x86_64-unknown-linux-musl/git-wt" /usr/local/bin/git-wt; \
  \
  curl -fsSL -o terraform.zip "https://releases.hashicorp.com/terraform/${TERRAFORM_VERSION}/terraform_${TERRAFORM_VERSION}_linux_amd64.zip"; \
  curl -fsSL -o terraform.sums "https://releases.hashicorp.com/terraform/${TERRAFORM_VERSION}/terraform_${TERRAFORM_VERSION}_SHA256SUMS"; \
  awk -v f="terraform_${TERRAFORM_VERSION}_linux_amd64.zip" '$2 == f { print $1 "  terraform.zip" }' terraform.sums | sha256sum -c -; \
  unzip -q terraform.zip terraform; \
  install -m 0755 terraform /usr/local/bin/terraform; \
  \
  f="shellcheck-v${SHELLCHECK_VERSION}.linux.x86_64.tar.xz"; \
  curl -fsSL -o shellcheck.tar.xz "https://github.com/koalaman/shellcheck/releases/download/v${SHELLCHECK_VERSION}/${f}"; \
  curl -fsSL -o shellcheck.json "https://api.github.com/repos/koalaman/shellcheck/releases/tags/v${SHELLCHECK_VERSION}"; \
  jq -r --arg f "$f" '.assets[] | select(.name == $f) | .digest | select(startswith("sha256:")) | ltrimstr("sha256:") + "  shellcheck.tar.xz"' shellcheck.json | sha256sum -c -; \
  tar -xJf shellcheck.tar.xz; \
  install -m 0755 "shellcheck-v${SHELLCHECK_VERSION}/shellcheck" /usr/local/bin/shellcheck; \
  \
  mkdir -p /usr/local/lib/docker/cli-plugins; \
  curl -fsSL -o compose "https://github.com/docker/compose/releases/download/v${DOCKER_COMPOSE_VERSION}/docker-compose-linux-x86_64"; \
  curl -fsSL -o compose.sums "https://github.com/docker/compose/releases/download/v${DOCKER_COMPOSE_VERSION}/checksums.txt"; \
  awk '{ n = $2; sub(/^\*/, "", n) } n == "docker-compose-linux-x86_64" { print $1 "  compose" }' compose.sums | sha256sum -c -; \
  install -m 0755 compose /usr/local/lib/docker/cli-plugins/docker-compose; \
  \
  curl -fsSL -o buildx "https://github.com/docker/buildx/releases/download/v${DOCKER_BUILDX_VERSION}/buildx-v${DOCKER_BUILDX_VERSION}.linux-amd64"; \
  curl -fsSL -o buildx.sums "https://github.com/docker/buildx/releases/download/v${DOCKER_BUILDX_VERSION}/checksums.txt"; \
  awk -v f="buildx-v${DOCKER_BUILDX_VERSION}.linux-amd64" '{ n = $2; sub(/^\*/, "", n) } n == f { print $1 "  buildx" }' buildx.sums | sha256sum -c -; \
  install -m 0755 buildx /usr/local/lib/docker/cli-plugins/docker-buildx; \
  \
  cd /; rm -rf "$tmp"

# Git from the release tarball, checked against kernel.org's sha256sums.asc,
# into /usr/local, ahead of Ubuntu's /usr/bin/git on every PATH - the apt
# package stays, since git-lfs depends on it. Built without gettext, Tcl/Tk
# (gitk, git gui) and Python (git p4), none of which a session uses, and
# without Rust: still optional (until Git 3.0), and it would fetch crates no
# checksum here covers. Its own bash completion replaces the older one Ubuntu's
# package ships.
RUN set -eux; \
  tmp="$(mktemp -d)"; cd "$tmp"; \
  curl -fsSL -o git.tar.xz "https://www.kernel.org/pub/software/scm/git/git-${GIT_VERSION}.tar.xz"; \
  curl -fsSL -o git.sums https://www.kernel.org/pub/software/scm/git/sha256sums.asc; \
  awk -v f="git-${GIT_VERSION}.tar.xz" '$2 == f { print $1 "  git.tar.xz" }' git.sums | sha256sum -c -; \
  tar -xJf git.tar.xz; \
  cd "git-${GIT_VERSION}"; \
  opts="prefix=/usr/local NO_GETTEXT=YesPlease NO_TCLTK=YesPlease NO_PYTHON=YesPlease NO_RUST=YesPlease USE_LIBPCRE2=YesPlease"; \
  make -j"$(nproc)" $opts all; \
  make $opts install; \
  install -D -m 0644 contrib/completion/git-completion.bash /usr/local/share/bash-completion/completions/git; \
  test "$(/usr/local/bin/git version)" = "git version ${GIT_VERSION}"; \
  cd /; rm -rf "$tmp"

# Node lives outside /home/dev: the home directory is bind-mounted at runtime and
# would shadow anything installed under it.
ENV NVM_DIR=/opt/nvm \
    COREPACK_HOME=/opt/corepack
RUN mkdir -p "$NVM_DIR" "$COREPACK_HOME" && chown dev:dev "$NVM_DIR" "$COREPACK_HOME"

USER dev
RUN set -eux; \
  PROFILE=/dev/null bash -c "curl -fsSL https://raw.githubusercontent.com/nvm-sh/nvm/v${NVM_VERSION}/install.sh | bash"; \
  . "$NVM_DIR/nvm.sh"; \
  for v in "${NODE_MAINTENANCE_VERSION}" "${NODE_VERSION}"; do \
    nvm install "$v"; \
    npm install -g "corepack@${COREPACK_VERSION}"; \
    npm install -g --force "pnpm@${PNPM_VERSION}"; \
    corepack enable yarn; \
    [ "$(pnpm -v)" = "${PNPM_VERSION}" ]; \
  done; \
  nvm alias default "${NODE_VERSION}"
# Each Node gets the same pinned corepack and pnpm, so `nvm use` keeps both.
# Node 25+ no longer bundles corepack, so it comes from npm like pnpm.
# pnpm is installed with npm rather than `corepack prepare`: pnpm 12 ships a
# native binary as an optional dependency, and the corepack cache holds only the
# JS wrapper - so every corepack-shimmed `pnpm` call re-downloads that binary.
# The corepack package also ships `pnpm`/`pnpx` shims; `--force` lets the real
# pnpm replace them, and corepack is enabled for yarn alone.

# Same reason as the pinned binaries above: non-interactive SSH sessions get the
# default PATH and never source ~/.bashrc, so the toolchain needs a stable home.
USER root
RUN set -eux; \
  for b in node npm npx corepack pnpm pnpx; do \
    if [ -x "/opt/nvm/versions/node/v${NODE_VERSION}/bin/$b" ]; then \
      ln -sf "/opt/nvm/versions/node/v${NODE_VERSION}/bin/$b" "/usr/local/bin/$b"; \
    fi; \
  done

# Rust and Ruby follow Node: installed as `dev` under /opt (the bind mount would
# shadow the home directory), so `rustup target add`, `cargo install` and
# `gem install` work without root and last until the next rebuild.
#
# rustup-init is checked against the .sha256 static.rust-lang.org publishes
# beside it; rustup then checks every toolchain component against the channel
# manifest's hashes. `minimal` plus clippy and rustfmt skips rust-docs, the
# largest component and one nothing here reads.
#
# Ruby is built from the release tarball, checked against the SHA-256 in
# ruby-lang.org's index.txt (name, url, sha1, sha256, sha512 per asset). It is
# built after Rust, with rustc on the PATH, so configure enables the JITs that
# need it. --disable-install-doc skips the rdoc/ri build.
ENV RUSTUP_HOME=/opt/rustup \
    CARGO_HOME=/opt/cargo
ENV PATH=/opt/cargo/bin:/opt/ruby/bin:${PATH}
RUN mkdir -p "$RUSTUP_HOME" "$CARGO_HOME" /opt/ruby && chown dev:dev "$RUSTUP_HOME" "$CARGO_HOME" /opt/ruby

USER dev
RUN set -eux; \
  tmp="$(mktemp -d)"; cd "$tmp"; \
  \
  base="https://static.rust-lang.org/rustup/archive/${RUSTUP_VERSION}/x86_64-unknown-linux-gnu"; \
  curl -fsSL -o rustup-init "${base}/rustup-init"; \
  curl -fsSL -o rustup-init.sha256 "${base}/rustup-init.sha256"; \
  awk '{ print $1 "  rustup-init" }' rustup-init.sha256 | sha256sum -c -; \
  chmod +x rustup-init; \
  ./rustup-init -y --no-modify-path --profile minimal --component clippy,rustfmt --default-toolchain "${RUST_VERSION}"; \
  \
  curl -fsSL -o ruby.index https://cache.ruby-lang.org/pub/ruby/index.txt; \
  url="https://cache.ruby-lang.org/pub/ruby/${RUBY_VERSION%.*}/ruby-${RUBY_VERSION}.tar.xz"; \
  curl -fsSL -o ruby.tar.xz "$url"; \
  awk -F'\t' -v u="$url" '$2 == u { print $4 "  ruby.tar.xz" }' ruby.index | sha256sum -c -; \
  tar -xJf ruby.tar.xz; \
  cd "ruby-${RUBY_VERSION}"; \
  ./configure --prefix=/opt/ruby --disable-install-doc; \
  make -j"$(nproc)"; \
  make install; \
  \
  cd /; rm -rf "$tmp"

# /usr/local/bin entries for the same reason as Node's symlinks above. Ruby's
# are plain symlinks (its scripts carry an absolute #!/opt/ruby/bin/ruby). The
# rustup proxies get wrappers instead: a proxy reads RUSTUP_HOME and CARGO_HOME,
# falling back to ~/.rustup and ~/.cargo - empty on the bind mount - in a shell
# that never sourced ~/.bashrc. `cargo install`/`gem install` output lands in
# /opt/cargo/bin and /opt/ruby/bin, which ~/.bashrc.d/devbox.sh puts on the PATH.
USER root
RUN set -eux; \
  for f in /opt/ruby/bin/*; do ln -sf "$f" "/usr/local/bin/${f##*/}"; done; \
  for f in /opt/cargo/bin/*; do \
    printf '#!/bin/sh\nexport RUSTUP_HOME="${RUSTUP_HOME:-/opt/rustup}" CARGO_HOME="${CARGO_HOME:-/opt/cargo}"\nexec %s "$@"\n' "$f" \
      >"/usr/local/bin/${f##*/}"; \
    chmod 0755 "/usr/local/bin/${f##*/}"; \
  done

# Bash completions for the pinned tools whose packages ship none (gh and
# docker-ce-cli do, git's comes with its build above), generated by the very binaries installed above - nothing is
# downloaded. /usr/local/share comes first in bash-completion's search path and
# each file is sourced on the first TAB after its command. npm's and pnpm's
# scripts ask the binary at TAB time, so `nvm use` keeps them right; nvm's own
# completion is sourced by home/.bashrc.d/devbox.sh. OMP updates itself in
# ~/.local/bin, so its file only runs OMP's own generator on the first TAB
# instead of freezing one version's subcommands here; Claude Code ships no
# generator.
RUN set -eux; \
  d=/usr/local/share/bash-completion/completions; \
  mkdir -p "$d"; \
  herdr completion bash >"$d/herdr"; \
  rustup completions bash rustup >"$d/rustup"; \
  rustup completions bash cargo >"$d/cargo"; \
  npm completion >"$d/npm"; \
  pnpm completion bash >"$d/pnpm"; \
  printf 'complete -C /usr/local/bin/terraform terraform\n' >"$d/terraform"; \
  printf '# Generated on the first TAB: omp updates itself.\neval "$(command omp completions bash 2>/dev/null)"\n' >"$d/omp"; \
  for f in "$d"/*; do test -s "$f"; bash -n "$f"; done

# Baked in as a fallback; compose bind-mounts the same paths read-only so host
# edits take effect without a rebuild.
COPY container/ /opt/devbox/container/
COPY home/ /opt/devbox/home/

# Symlink, not a copy: the target is the read-only ./container bind mount, so a
# host edit is live without a rebuild. /usr/local/bin is on the default
# non-interactive sshd PATH, which `ssh devbox 'devbox-ports'` needs.
RUN ln -sf /opt/devbox/container/devbox-ports /usr/local/bin/devbox-ports

# Which machine an agent runs on: the launchers export DEVBOX_ENV=devbox when
# this file exists, laptop otherwise. In the image layer, root-owned, because
# nothing in the bind-mounted home may decide it, and a file rather than ENV
# because sshd starts every session with a fresh environment.
RUN printf 'devbox\n' >/etc/devbox-env

# The container has no root process at runtime: sshd runs as `dev` and only ever
# authenticates the user it already runs as (UsePAM no, pubkey-only), so it needs
# neither /etc/shadow nor setuid. User namespaces are not configured on the host,
# so container root would be host UID 0 in a runtime escape.
USER dev
WORKDIR /home/dev
ENTRYPOINT ["/opt/devbox/container/entrypoint.sh"]
