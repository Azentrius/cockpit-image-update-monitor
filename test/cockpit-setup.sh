#!/bin/sh
# SPDX-License-Identifier: Apache-2.0
# Prepares a throw-away machine for test/cockpit-session.py (CI, test workflow: job cockpit on
# the Ubuntu runner, job e2e-vm in Debian, Ubuntu and Rocky Linux VMs; never a server with real
# containers):
#   - two Cockpit users with the passwords given: ADMIN_USER in the administrators' group (sudo,
#     on the RHEL rebuilds wheel), PLAIN_USER not,
#   - no skopeo (the page installs it) and no XDG_CONFIG_HOME for everyone (see below),
#   - a local registry (127.0.0.1:5000) and the compose project "imgupd-ui": its container runs
#     busybox 1.36.1 under the tag localhost:5000/imgupd-ui/app:1, while that tag points to
#     busybox 1.37.0 by now, in the registry and here (pulled, not rolled out).
# Prints APP, OLD_ID and NEW_ID for the session test (KEY=value lines, for $GITHUB_ENV); all
# other output goes to stderr.
#
#   sudo env ADMIN_USER=… ADMIN_PW=… PLAIN_USER=… PLAIN_PW=… sh test/cockpit-setup.sh >> "$GITHUB_ENV"
set -eu
: "${ADMIN_USER:?}" "${ADMIN_PW:?}" "${PLAIN_USER:?}" "${PLAIN_PW:?}"
REG=localhost:5000
IMG=$REG/imgupd-ui/app:1
DIR=/opt/imgupd-ui
REGISTRY_IMAGE=${REGISTRY_IMAGE:-registry:2.8.3}

# The GitHub runner image sets XDG_CONFIG_HOME=/home/runner/.config for everyone in
# /etc/environment: Cockpit's bridge, started for another user, then fails on the runner's
# config folder and the login ends with 401. The test users get their own.
if grep -q '^XDG_CONFIG_HOME=' /etc/environment 2> /dev/null; then
    echo "removing XDG_CONFIG_HOME from /etc/environment" >&2
    sed -i '/^XDG_CONFIG_HOME=/d' /etc/environment
fi
# The runner image brings skopeo, and the job e2e-vm installs it for the end-to-end test before
# this; the page is to install it itself.
if dpkg -s skopeo > /dev/null 2>&1; then
    echo "removing the runner's skopeo" >&2
    DEBIAN_FRONTEND=noninteractive apt-get remove -y -qq skopeo > /dev/null
elif command -v dnf > /dev/null 2>&1 && rpm -q --quiet skopeo; then
    echo "removing skopeo" >&2
    dnf remove -y -q skopeo > /dev/null
fi
admin=sudo
getent group sudo > /dev/null || admin=wheel
useradd -m -s /bin/bash -G "$admin" "$ADMIN_USER"
useradd -m -s /bin/bash "$PLAIN_USER"
printf '%s:%s\n%s:%s\n' "$ADMIN_USER" "$ADMIN_PW" "$PLAIN_USER" "$PLAIN_PW" | chpasswd

docker run -d --name imgupd-ui-registry -p 127.0.0.1:5000:5000 "$REGISTRY_IMAGE" > /dev/null
i=0
until curl -fs "http://$REG/v2/" > /dev/null; do
    i=$((i + 1))
    [ "$i" -lt 60 ] || { echo "the registry does not answer" >&2; exit 1; }
    sleep 1
done
docker pull -q busybox:1.36.1 > /dev/null
docker pull -q busybox:1.37.0 > /dev/null
docker tag busybox:1.36.1 "$IMG"
docker push -q "$IMG" > /dev/null
mkdir -p "$DIR"
cat > "$DIR/compose.yml" <<EOF
services:
  app:
    image: $IMG
    command: ["sleep", "infinity"]
EOF
docker compose -p imgupd-ui -f "$DIR/compose.yml" up -d >&2
# A newer build under the same tag: in the registry, and pulled here, not rolled out yet.
docker tag busybox:1.37.0 "$IMG"
docker push -q "$IMG" > /dev/null
docker ps --format '{{.Names}}  {{.Image}}' >&2
echo "APP=imgupd-ui-app-1"
echo "OLD_ID=$(docker image inspect -f '{{.Id}}' busybox:1.36.1)"
echo "NEW_ID=$(docker image inspect -f '{{.Id}}' busybox:1.37.0)"
