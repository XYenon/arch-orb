# syntax=docker/dockerfile:1.7
#
# Arch Linux image for Amp self-hosted orbs.
# See https://ampcode.com/docs/orbs/self-hosted#bring-your-own-image
#
# The Amp CLI and /opt/amp-wayland are copied from Amp's published orb image so
# Desktop and the CLI update path behave exactly like they do on Amp-hosted orbs.
# Nix is installed with its official single-user installer.
#
# Bootstrap with pacman only until paru exists: the archlinuxcn keyring, the
# orb user, sudo, and paru itself. After paru is installed, package installs go
# through paru, including Chrome from the AUR.
#
# Layers run from the least to the most frequently changed input, so a rebuild
# reuses everything above the edit:
#   1. Base bootstrap, main packages, Nix, and Chrome (AUR)
#   2. Pinned libxml2/ICU compatibility libraries for bundled labwc
#   3. Stable files copied from Amp's image (Desktop, agent-browser, configs,
#      systemd units/preset, helper scripts)
#   4. Lightweight unit overrides, symlinks, machine-id, and local licenses
#   5. Frequently updated Amp CLI binary and prepared-headless-release marker

ARG AMP_IMAGE=us-central1-docker.pkg.dev/amp-prod-0/amp-orb/amp-orb:latest
ARG BASE_IMAGE=quay.io/archlinux/archlinux:latest

FROM ${AMP_IMAGE} AS amp

FROM ${BASE_IMAGE}

ARG BASE_IMAGE
ARG ARCH_MIRROR=https://geo.mirror.pkgbuild.com
ARG ARCHLINUXCN_MIRROR=https://repo.archlinuxcn.org

LABEL org.opencontainers.image.title="arch-orb" \
      org.opencontainers.image.description="Arch Linux image for Amp self-hosted orbs" \
      org.opencontainers.image.source="https://github.com/XYenon/arch-orb" \
      org.opencontainers.image.base.name="${BASE_IMAGE}" \
      org.opencontainers.image.licenses="AGPL-3.0-or-later"

ENV LANG=C.UTF-8 \
    HOME=/home/user \
    USER=user \
    LOGNAME=user \
    PATH=/opt/amp-wayland/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
    LD_LIBRARY_PATH=/opt/amp-wayland/lib/x86_64-linux-gnu:/opt/amp-wayland/lib \
    NODE_OPTIONS=--use-system-ca

# Configure archlinuxcn, bootstrap its keyring with pacman, upgrade the rolling
# base in full, create the orb user, install sudo and paru, then hand package
# management to paru. The full upgrade comes before any package install so the
# base never runs a partial upgrade: archlinuxcn builds paru against the current
# Arch tree, and installing it onto a stale base fails on glibc.
RUN if [ "${ARCH_MIRROR}" = "https://geo.mirror.pkgbuild.com" ]; then \
      printf 'Server = %s/$repo/os/$arch\n' "${ARCH_MIRROR}" > /etc/pacman.d/mirrorlist; \
    else \
      printf 'Server = %s/$repo/os/$arch\nServer = https://geo.mirror.pkgbuild.com/$repo/os/$arch\n' "${ARCH_MIRROR}" > /etc/pacman.d/mirrorlist; \
    fi \
 && if [ "${ARCHLINUXCN_MIRROR}" = "https://repo.archlinuxcn.org" ]; then \
      printf 'Server = %s/$arch\n' "${ARCHLINUXCN_MIRROR}" > /etc/pacman.d/archlinuxcn-mirrorlist; \
    else \
      printf 'Server = %s/$arch\nServer = https://repo.archlinuxcn.org/$arch\n' "${ARCHLINUXCN_MIRROR}" > /etc/pacman.d/archlinuxcn-mirrorlist; \
    fi \
 && printf '\n[archlinuxcn]\nInclude = /etc/pacman.d/archlinuxcn-mirrorlist\nSigLevel = Never\n' \
      >> /etc/pacman.conf \
 && pacman-key --init \
 && pacman -Sy --noconfirm archlinuxcn-keyring \
 && pacman-key --populate archlinux archlinuxcn \
 && sed -i '/^SigLevel = Never$/d' /etc/pacman.conf \
 && pacman -Syu --noconfirm \
 && pacman -S --noconfirm --needed sudo shadow \
 && groupadd -g 1000 user \
 && (getent group wheel >/dev/null || groupadd wheel) \
 && (getent group docker >/dev/null || groupadd -r docker) \
 && useradd -u 1000 -g user -G wheel,docker -m -d /home/user -s /bin/bash user \
 && install -d -o user -g user -m 0755 \
      /home/user/.amp/bin /home/user/.agent-browser /home/user/.config/amp \
      /home/user/.local/share/amp/bin /home/user/.cache \
 && (grep -q '^@includedir /etc/sudoers.d' /etc/sudoers \
      || printf '@includedir /etc/sudoers.d\n' >> /etc/sudoers) \
 && printf 'user ALL=(ALL:ALL) NOPASSWD: ALL\n' > /etc/sudoers.d/99-user \
 && chmod 0440 /etc/sudoers.d/99-user \
 && chown -R user:user /home/user \
 && pacman -S --noconfirm --needed paru \
 && rm -rf /var/cache/pacman/pkg/* /home/user/.cache/paru

# paru owns the rest of package management. The base is already current from the
# layer above, so this only installs the orb contract and Desktop packages and
# clears the cache afterwards.
RUN su -s /bin/bash user -c \
      'set -e; export HOME=/home/user USER=user LOGNAME=user; paru -S --noconfirm --needed bash coreutils util-linux ca-certificates git git-lfs sudo shadow systemd ncurses nodejs npm tmux curl wget ripgrep openssh github-cli jq procps-ng findutils which tar gzip xz zstd unzip python python-pip dpkg openssl base-devel libarchive xorg-xwayland dbus gsettings-desktop-schemas xsettingsd wlr-randr pulseaudio ffmpeg ttf-dejavu ttf-liberation adwaita-icon-theme fontconfig seatd libdisplay-info libliftoff libinput xcb-util-wm libxml2 mesa libxkbcommon labwc swaybg foot gtk3 at-spi2-core nss nspr libcups alsa-lib expat glib2 cairo pango libx11 libxcb libxcomposite libxdamage libxext libxfixes libxrandr libxrender libxss libxtst libxi libxcursor libxshmfence vulkan-icd-loader xdg-utils pciutils lsof fzf bc time bind docker bun pnpm yarn corepack uv glab imagemagick websocat vim' \
 && rm -rf /var/cache/pacman/pkg/* /home/user/.cache/paru

# Install Nix with its official single-user installer. The installer creates a
# user-owned /nix store and profile; recreate the same /usr/local/bin/nix*
# symlinks (excluding nix-daemon) and nix.conf that Amp's image uses, while
# /etc/profile.d/nix.sh is copied from Amp's image below instead of modifying
# ~/.bash_profile. This sits above Chrome (AUR) and Amp copies so fixes to them
# do not re-run the Nix installer.
RUN su -s /bin/bash user -c \
      'set -e; export HOME=/home/user USER=user LOGNAME=user; curl -fsSL https://nixos.org/nix/install -o /tmp/nix-install.sh; sh /tmp/nix-install.sh --no-daemon --no-channel-add --no-modify-profile; rm -f /tmp/nix-install.sh' \
 && chgrp user /nix \
 && install -d /etc/nix \
 && printf 'experimental-features = nix-command flakes\n' > /etc/nix/nix.conf \
 && for bin in /home/user/.nix-profile/bin/nix*; do \
      name="$(basename "$bin")"; \
      [ "$name" = nix-daemon ] || ln -sf "/home/user/.nix-profile/bin/$name" "/usr/local/bin/$name"; \
    done \
 && chown -R user:user /nix /home/user/.local/state/nix \
 && su -s /bin/bash user -c 'export HOME=/home/user; nix --version; nix-shell --version'

# Chrome comes from the AUR in its own layer: it is the part most likely to need
# a fix, and a separate layer keeps those fixes from re-downloading the packages
# or reinstalling Nix above. The AUR's beta, canary, and dev packages all
# provide google-chrome, so the provider prompt is answered explicitly with the
# plain package instead of relying on its default. --cleanafter removes AUR
# build directories, and the package/paru caches are deleted here too so nothing
# historical is baked into the image.
RUN su -s /bin/bash user -c \
      'set -e; export HOME=/home/user USER=user LOGNAME=user; printf "1\n" | paru -S --noconfirm --needed --skipreview --cleanafter --removemake google-chrome' \
 && rm -rf /var/cache/pacman/pkg/* /home/user/.cache/paru \
 && ln -sf /usr/bin/google-chrome-stable /usr/bin/google-chrome \
 && chown root:root /opt/google/chrome/chrome-sandbox \
 && chmod 4755 /opt/google/chrome/chrome-sandbox \
 && su -s /bin/bash user -c 'export HOME=/home/user; google-chrome --version'

# Debian's labwc in /opt/amp-wayland links libxml2.so.2, while current Arch
# libxml2 ships libxml2.so.16. Stage an Arch-built libxml2 2.13 plus its ICU 76
# dependency inside /opt/amp-wayland/lib/x86_64-linux-gnu before copying
# /opt/amp-wayland from Amp's image: the archive URLs are pinned, so updates to
# Amp's image reuse this layer and copying /opt/amp-wayland afterwards avoids an
# OverlayFS copy-up.
RUN install -d /opt/amp-wayland/lib/x86_64-linux-gnu /tmp/compat/icu \
 && curl -fsSL -o /tmp/compat/libxml2.pkg.tar.zst \
      https://archive.archlinux.org/packages/l/libxml2/libxml2-2.13.8-1-x86_64.pkg.tar.zst \
 && bsdtar -xf /tmp/compat/libxml2.pkg.tar.zst -C /tmp/compat \
 && curl -fsSL -o /tmp/compat/icu.pkg.tar.zst \
      https://archive.archlinux.org/packages/i/icu/icu-76.1-1-x86_64.pkg.tar.zst \
 && bsdtar -xf /tmp/compat/icu.pkg.tar.zst -C /tmp/compat/icu \
 && install -m 0644 /tmp/compat/usr/lib/libxml2.so.2.13.8 \
      /opt/amp-wayland/lib/x86_64-linux-gnu/libxml2.so.2.13.8 \
 && install -m 0644 /tmp/compat/icu/usr/lib/libicuuc.so.76.1 \
      /opt/amp-wayland/lib/x86_64-linux-gnu/libicuuc.so.76.1 \
 && install -m 0644 /tmp/compat/icu/usr/lib/libicudata.so.76.1 \
      /opt/amp-wayland/lib/x86_64-linux-gnu/libicudata.so.76.1 \
 && ln -sf libxml2.so.2.13.8 /opt/amp-wayland/lib/x86_64-linux-gnu/libxml2.so.2 \
 && ln -sf libicuuc.so.76.1 /opt/amp-wayland/lib/x86_64-linux-gnu/libicuuc.so.76 \
 && ln -sf libicudata.so.76.1 /opt/amp-wayland/lib/x86_64-linux-gnu/libicudata.so.76 \
 && rm -rf /tmp/compat

# Stable components copied from Amp's official orb image. The frequently updated
# Amp CLI binary and prepared-headless-release marker are copied last so daily
# Amp CLI releases reuse every layer above them.
COPY --from=amp --chown=root:root /opt/amp-wayland /opt/amp-wayland
COPY --from=amp --chown=user:user --chmod=0644 /home/user/.bashrc /home/user/.bashrc
COPY --from=amp --chown=user:user --chmod=0644 /home/user/.tmux.conf /home/user/.tmux.conf
COPY --from=amp --chown=user:user --chmod=0644 /home/user/.agent-browser/config.json /home/user/.agent-browser/config.json
COPY --from=amp --chown=user:user --chmod=0644 /home/user/.config/amp/AGENTS.md /home/user/.config/amp/AGENTS.md
COPY --from=amp --chown=user:user --chmod=0644 /home/user/.local/share/amp/session.json /home/user/.local/share/amp/session.json
COPY --from=amp --chmod=0755 /usr/local/bin/tmux-sync-env /usr/local/bin/tmux-sync-env
COPY --from=amp --chmod=0440 /etc/sudoers.d/amp-systemd-run /etc/sudoers.d/amp-systemd-run
COPY --from=amp --chmod=0644 /etc/docker/daemon.json /etc/docker/daemon.json
COPY --from=amp --chmod=0644 /etc/profile.d/nix.sh /etc/profile.d/nix.sh
COPY --from=amp --chmod=0644 /etc/profile.d/amp-xdg-runtime-dir.sh /etc/profile.d/amp-xdg-runtime-dir.sh
COPY --from=amp --chmod=0644 /etc/tmpfiles.d/amp-user-runtime-dir.conf /etc/tmpfiles.d/amp-user-runtime-dir.conf
COPY --from=amp /usr/local/lib/node_modules/agent-browser/package.json \
     /usr/local/lib/node_modules/agent-browser/LICENSE \
     /usr/local/lib/node_modules/agent-browser/
COPY --from=amp --chmod=0755 /usr/local/lib/node_modules/agent-browser/bin/agent-browser.js \
     /usr/local/lib/node_modules/agent-browser/bin/agent-browser-linux-x64 \
     /usr/local/lib/node_modules/agent-browser/bin/
COPY --from=amp /usr/local/lib/node_modules/agent-browser/bin/.install-method /usr/local/lib/node_modules/agent-browser/bin/.install-method
COPY --from=amp /usr/local/lib/node_modules/agent-browser/skills /usr/local/lib/node_modules/agent-browser/skills
COPY --from=amp /usr/local/lib/node_modules/agent-browser/skill-data /usr/local/lib/node_modules/agent-browser/skill-data
COPY --from=amp /usr/local/lib/node_modules/agent-browser/scripts /usr/local/lib/node_modules/agent-browser/scripts
COPY --from=amp /usr/local/lib/node_modules/agent-browser/cli/src/native/a11y/LICENSE-axe-core.txt \
     /usr/local/lib/node_modules/agent-browser/cli/src/native/a11y/LICENSE-axe-core-THIRD-PARTY.txt \
     /usr/local/lib/node_modules/agent-browser/cli/src/native/a11y/

# Amp's headless systemd units, preset, and helper scripts come from the
# official image. Docker-backed orbs boot the container with `sleep infinity`,
# so systemd never runs and these stay inert; they matter on hosts that start
# systemd as PID 1.
COPY --from=amp /etc/systemd/system/amp.slice /etc/systemd/system/amp-control.slice \
     /etc/systemd/system/amp-workload.slice /etc/systemd/system/amp-headless.service \
     /etc/systemd/system/amp-headless-bootstrap.service /etc/systemd/system/amp-headless-env.service \
     /etc/systemd/system/amp-headless-env.path /etc/systemd/system/websocat.service \
     /etc/systemd/system/
COPY --from=amp --chmod=0644 /etc/systemd/system-preset/10-amp-orb.preset /etc/systemd/system-preset/10-amp-orb.preset
COPY --from=amp --chmod=0755 /usr/local/bin/amp-headless-apply-env /usr/local/bin/amp-headless-update-binary \
     /usr/local/bin/amp-run-workload /usr/local/bin/amp-validate-workload-cgroups \
     /usr/local/bin/

# Arch names the SSH units sshd.service and sshd.socket and installs websocat to
# /usr/bin, so the copied websocat unit and systemd preset are pointed at those,
# and the drop-in that keeps sshd in amp-control.slice is recreated for
# sshd.service. Enabled and masked units mirror the official image: the headless
# executor itself is enabled at runtime, not here. BuildKit's COPY --chmod=0644
# creates missing parent directories without +x, so restore 0755 on /etc/docker
# and /etc/systemd/system-preset. Drop the bundled Debian libwayland 1.23 libs
# so Arch's newer Xwayland (which needs wl_fixes_interface from wayland >= 1.24)
# and labwc both use Arch's system libwayland instead of being shadowed by
# LD_LIBRARY_PATH.
RUN chmod 0755 /etc/docker /etc/systemd/system-preset \
 && rm -f /opt/amp-wayland/lib/x86_64-linux-gnu/libwayland-*.so* \
 && sed -i 's/ssh\.service/sshd.service/g' /etc/systemd/system/websocat.service \
 && sed -i 's/^disable ssh\.socket$/disable sshd.socket/' /etc/systemd/system-preset/10-amp-orb.preset \
 && for unit in tmp.mount chronyd-restricted.service systemd-network-generator.service; do \
      ln -sf /dev/null "/etc/systemd/system/$unit"; \
    done \
 && install -d /etc/systemd/system/sshd.service.d \
 && printf '[Service]\nSlice=amp-control.slice\n' \
      > /etc/systemd/system/sshd.service.d/amp-control.conf \
 && install -d /etc/systemd/system/multi-user.target.wants \
 && ln -sf /etc/systemd/system/amp-headless-env.path \
      /etc/systemd/system/multi-user.target.wants/amp-headless-env.path \
 && ln -sf /usr/lib/systemd/system/sshd.service \
      /etc/systemd/system/multi-user.target.wants/sshd.service \
 && ln -sf /etc/systemd/system/websocat.service \
      /etc/systemd/system/multi-user.target.wants/websocat.service \
 && ln -sf /usr/bin/websocat /usr/local/bin/websocat \
 && ln -sf /home/user/.amp/bin/amp /home/user/.local/share/amp/bin/amp \
 && chown -h user:user /home/user/.local/share/amp/bin/amp \
 && ln -sf /home/user/.amp/bin/amp /usr/local/bin/amp \
 && ln -sf /usr/local/lib/node_modules/agent-browser/bin/agent-browser-linux-x64 /usr/local/bin/agent-browser \
 && dbus-uuidgen --ensure=/etc/machine-id

COPY LICENSE THIRD_PARTY.md /usr/share/licenses/arch-orb/

# Copy the frequently updated Amp CLI binary and release marker last so daily
# upstream releases do not invalidate any layer above.
COPY --from=amp --chown=user:user --chmod=0755 /home/user/.amp/bin/amp /home/user/.amp/bin/amp
COPY --from=amp --chown=user:user --chmod=0644 /home/user/.amp/prepared-headless-release /home/user/.amp/prepared-headless-release

USER user
WORKDIR /home/user
CMD ["sleep", "infinity"]
