# Ubuntu image with the real packages the baseline configures, used by the
# bats tests (stage "test") and by the systemd test (stage "systemd").

FROM ubuntu:26.04 AS test
RUN apt-get update \
    && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
        openssh-server ufw fail2ban python3-systemd iptables bats \
    && rm -rf /var/lib/apt/lists/*
WORKDIR /src
COPY . .
CMD ["bats", "--print-output-on-failure", "tests"]

# Same packages plus systemd as PID 1 and the project installed for real.
FROM test AS systemd
RUN apt-get update \
    && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
        systemd systemd-sysv dbus make \
    && rm -rf /var/lib/apt/lists/* \
    && make install
CMD ["/lib/systemd/systemd"]
