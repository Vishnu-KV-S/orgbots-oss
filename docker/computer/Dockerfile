# syntax=docker/dockerfile:1.7
#
# The bots' computer: a Linux desktop with Google Chrome on it, and the service the
# runtime drives it through (`runtime.computer`). Each organization gets one of its own
# (`runtime.gateway.computers`): a window per bot, logins that persist, and nothing of
# another organization's.
#
#   scripts/computer.sh build           # the runtime starts each organization's from it
#   /desktop/ on the runtime            # an organization's desktop, through its
#                                       # signed-in proxy
#
# It publishes no port: everything listens on loopback, and the runtime comes in
# through `docker exec` (runtime.gateway.computer_link).
#
# What runs inside (docker/computer/supervisord.conf):
#   display   TigerVNC's Xvnc — an X server whose screen is also a VNC server
#   windows   openbox — every window maximised, no title bars
#   desktop   noVNC — the VNC screen in a browser tab; its WebSocket asks for the
#             computer's token (runtime.computer.desktopauth)
#   computer  the service; it starts Chrome itself, one process per browser profile
#
# The same image is also the bots' shell (`python -m runtime.computer.shell`), the
# sibling container their commands run in, apart from the browser.
#
# Chrome comes from Google's own apt repository, and only a rebuild updates it — do it
# for security releases:  docker compose build --pull computer

ARG UBUNTU=24.04

# The system-call filter every bot command runs under (docker/computer/command-seccomp.py,
# runtime.computer.terminal), compiled for this image's own architecture. libseccomp's
# Python bindings are needed only here, not in the image.
FROM ubuntu:${UBUNTU} AS seccomp
RUN apt-get update \
 && apt-get install -y --no-install-recommends python3 python3-seccomp \
 && rm -rf /var/lib/apt/lists/*
COPY docker/computer/command-seccomp.py /build/command-seccomp.py
RUN python3 /build/command-seccomp.py /build/command-seccomp.bpf \
 && test -s /build/command-seccomp.bpf

FROM ubuntu:${UBUNTU}

ENV DEBIAN_FRONTEND=noninteractive \
    LANG=en_US.UTF-8 \
    LC_ALL=en_US.UTF-8 \
    PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1

# The desktop, graphics drivers (Mesa's; organizations' computers draw in software,
# since no tenant is given the host's GPU),
# fonts a real machine has (a page that finds none looks broken, and odd), and the tools
# a bot's terminal is likely to want. xdotool is the desktop's mouse for a person holding
# a screen (runtime.computer.engine.Pointer): a real click, where a protocol's gives itself away.
# ImageMagick's `import` captures the whole screen for a bot's `point`, and bots' commands
# get its `convert`. libatomic1: Playwright's driver (Node.js) needs it since 1.65.
# ffmpeg: its ffprobe is how a bot measures a video or a recording it has in /workspace.
# socat: the runtime's only way in — `docker exec … socat - TCP:127.0.0.1:<port>`, since
# the computer publishes no port (runtime.gateway.computer_link).
RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      ca-certificates curl gnupg locales tzdata dbus-x11 xdg-utils util-linux \
      tigervnc-standalone-server openbox supervisor xdotool imagemagick \
      mesa-vulkan-drivers libgl1-mesa-dri libegl1 \
      fonts-liberation fonts-dejavu-core fonts-noto-core fonts-noto-cjk fonts-noto-color-emoji \
      python3.12 python3-pip python3-venv bubblewrap \
      libatomic1 socat \
      git jq less nano file zip unzip wget ripgrep ffmpeg \
 && sed -i 's/^# *en_US.UTF-8/en_US.UTF-8/' /etc/locale.gen && locale-gen \
 && tr -d '-' < /proc/sys/kernel/random/uuid > /etc/machine-id \
 && install -d -m 1777 /tmp/.X11-unix \
 && rm -rf /var/lib/apt/lists/*

# noVNC (the whole desktop in a browser tab), from its own releases: Ubuntu's package
# brings Node.js, numpy and OpenStack's configuration library with it. websockify's
# numpy, requests, jwcrypto and redis are for speed-ups and token plugins it imports only
# if they are there.
ARG NOVNC_VERSION=1.7.0
ARG WEBSOCKIFY_VERSION=0.13.0
RUN curl -fsSL "https://github.com/novnc/noVNC/archive/refs/tags/v${NOVNC_VERSION}.tar.gz" \
      | tar -xz -C /opt \
 && mv "/opt/noVNC-${NOVNC_VERSION}" /opt/novnc \
 && ln -s vnc.html /opt/novnc/index.html \
 && python3 -m venv /opt/websockify \
 && /opt/websockify/bin/pip install --no-cache-dir --no-deps "websockify==${WEBSOCKIFY_VERSION}"

# Google Chrome, signed by Google's key, for this machine's architecture: Google
# publishes it for amd64 and, since July 2026, arm64, so an Apple Silicon Mac builds a
# native image rather than an emulated one. A dropped download is retried.
RUN curl -fsSL https://dl.google.com/linux/linux_signing_key.pub \
      | gpg --dearmor -o /usr/share/keyrings/google-chrome.gpg \
 && echo "deb [arch=$(dpkg --print-architecture) signed-by=/usr/share/keyrings/google-chrome.gpg] https://dl.google.com/linux/chrome/deb/ stable main" \
      > /etc/apt/sources.list.d/google-chrome.list \
 && apt-get -o Acquire::Retries=10 update \
 && apt-get -o Acquire::Retries=10 install -y --no-install-recommends google-chrome-stable \
 && rm -rf /var/lib/apt/lists/*

# The service's Python packages, from the repository's lock file — the same versions the
# runtime is tested with. Only `runtime.computer` is copied in, and it imports nothing
# else from the runtime (.importlinter).
COPY --from=ghcr.io/astral-sh/uv:0.12 /uv /usr/local/bin/uv
WORKDIR /opt/computer
COPY pyproject.toml uv.lock ./
RUN UV_PROJECT_ENVIRONMENT=/opt/computer/venv UV_PYTHON_DOWNLOADS=never \
    uv sync --frozen --no-dev --extra computer --no-install-project --python /usr/bin/python3.12 \
 && rm -rf /root/.cache
COPY src/runtime/__init__.py src/runtime/__init__.py
COPY src/runtime/computer src/runtime/computer

# Ubuntu's image comes with a user at uid 1000; the computer's own takes its place.
RUN userdel --remove ubuntu 2>/dev/null; \
    useradd --create-home --uid 1000 --shell /bin/bash computer \
 && mkdir -p /data/profiles /data/workspaces /run/shell \
 && chown computer:computer /data/profiles /data/workspaces /run/shell

COPY docker/computer/supervisord.conf /etc/computer/supervisord.conf
COPY docker/computer/openbox.xml /etc/computer/openbox.xml
# Chrome's policies: the image's own (chrome-policies.json), merged at every start with
# the server's (the JIT and URL blocklist settings, runtime.computer.policies) into
# Chrome's managed folder. That folder is the computer's to write (a tmpfs when the root
# file system is read-only); the image's copy is root's and read-only.
COPY --chmod=0444 docker/computer/chrome-policies.json /usr/share/orgbots/chrome-policies.json
COPY --from=seccomp --chmod=0444 /build/command-seccomp.bpf /usr/share/orgbots/command-seccomp.bpf
RUN install -d -o computer -g computer -m 0755 /etc/opt/chrome/policies/managed \
 && chmod 0755 /usr/share/orgbots
COPY docker/computer/start-computer /usr/local/bin/start-computer

ENV PATH=/opt/computer/venv/bin:$PATH \
    PYTHONPATH=/opt/computer/src \
    DISPLAY=:1 \
    COMPUTER_SCREEN=1440x900 \
    COMPUTER_BROWSER=desktop \
    COMPUTER_CHROME_PATH=/usr/bin/google-chrome \
    RUNTIME_COMPUTER_HOST=127.0.0.1 \
    COMPUTER_CALLERS=loopback \
    RUNTIME_COMPUTER_PORT=8020 \
    RUNTIME_COMPUTER_PROFILE=/data/profiles/default \
    RUNTIME_COMPUTER_WORKSPACE=/data/workspaces/workspace

USER computer
HEALTHCHECK --interval=10s --timeout=5s --start-period=30s --retries=3 \
  CMD curl -fsS http://127.0.0.1:8020/healthz || exit 1
CMD ["supervisord", "-n", "-c", "/etc/computer/supervisord.conf"]
