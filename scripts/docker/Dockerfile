# Base image for lh tests that could delete files if lh has a bug.
# Built and run by scripts/docker-test.sh, which streams the lh binary and the
# test scripts into each container, so this image never changes between runs.
# Debian slim: the same glibc and GNU tools as most Linux machines and CI.
FROM debian:trixie-slim

RUN apt-get update \
    && apt-get install -y --no-install-recommends git \
    && rm -rf /var/lib/apt/lists/* \
    && useradd -m -u 1000 tester

ENV LH_TEST_CONTAINER=1
USER tester
WORKDIR /home/tester
