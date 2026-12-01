FROM docker.io/library/debian:12
RUN apt-get update && apt-get install -y --no-install-recommends openssh-server iproute2 ca-certificates \
    && rm -rf /var/lib/apt/lists/* \
    && mkdir -p /run/sshd /run/lock /run/systemd/system \
    && rm -f /etc/ssh/ssh_host_*_key /etc/ssh/ssh_host_*_key.pub
COPY systemctl /usr/local/bin/systemctl
COPY policy-rc.d /usr/sbin/policy-rc.d
CMD ["/bin/sh", "-c", "ssh-keygen -A && exec /usr/sbin/sshd -D -e -o PermitRootLogin=prohibit-password -o PasswordAuthentication=no -o AllowTcpForwarding=local"]
