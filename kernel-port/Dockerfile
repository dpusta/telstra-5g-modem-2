FROM debian:trixie-slim
RUN apt-get update && apt-get install -y --no-install-recommends \
    bc bison busybox-static ca-certificates cpio curl device-tree-compiler \
    flex gcc kmod libelf-dev libssl-dev make openssl patch python3 rsync xz-utils \
  && rm -rf /var/lib/apt/lists/*
WORKDIR /k
