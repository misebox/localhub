# Throwaway environment for lh tests that could delete files if lh has a bug.
# Built and run by scripts/docker-test.sh. The lh binary and the test scripts
# are copied in, so the container needs no mounts.
FROM alpine:3.21

RUN apk add --no-cache bash git coreutils findutils \
    && adduser -D tester

COPY lh /opt/lh-test/bin/lh
COPY e2e.sh e2e-isolated.sh /opt/lh-test/scripts/

ENV LH_TEST_CONTAINER=1
USER tester
WORKDIR /home/tester
