# Base image for lh tests that could delete files if lh has a bug.
# Built and run by scripts/docker-test.sh, which streams lh and e2e.sh into
# each container, so this image never changes between runs.
# /etc/lh-test-container marks this image; scripts/docker/container.sh checks
# for it before every command it runs in the container.
# Debian slim: the same glibc and GNU tools as most Linux machines and CI.
# sqlite3 makes the old databases that the upgrade tests start from.
FROM debian:trixie-slim

RUN apt-get update \
    && apt-get install -y --no-install-recommends git sqlite3 \
    && rm -rf /var/lib/apt/lists/* \
    && useradd -m -u 1000 tester \
    && touch /etc/lh-test-container

USER tester
WORKDIR /home/tester
