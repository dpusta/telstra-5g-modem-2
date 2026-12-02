# Build container (arm64 host recommended: the VM tests run aarch64 guests). Mount the repo at /exp; /b is the work folder.
FROM debian:trixie-slim
RUN apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
	squashfs-tools e2fsprogs fdisk python3 curl ca-certificates file binutils binutils-aarch64-linux-gnu xz-utils zstd \
	rsync cpio openssh-client qemu-system-arm qemu-utils gcc gcc-aarch64-linux-gnu make flex bison bc libssl-dev libelf-dev git \
	&& rm -rf /var/lib/apt/lists/*
WORKDIR /b
