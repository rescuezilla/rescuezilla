# Container for the QEMU backend of the integration test suite (integration_test.py --backend qemu).
# Runs arm64 (and amd64) guests with QEMU, emulated (TCG) or with KVM when /dev/kvm is passed in.
# See README.md in this folder.
FROM ubuntu:stonking
RUN apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install --yes --no-install-recommends \
        qemu-system-arm qemu-efi-aarch64 qemu-system-x86 ovmf qemu-utils \
        python3 openssh-client netcat-openbsd iproute2 iputils-ping procps \
        xorriso genisoimage cloud-image-utils ca-certificates curl cpio xz-utils \
    && rm -rf /var/lib/apt/lists/*
WORKDIR /home/rescuezilla/src/integration-test
