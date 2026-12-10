FROM docker.io/library/debian:trixie-slim

ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update -qq \
 && apt-get install -y -qq --no-install-recommends \
      build-essential \
      bzip2 \
      ca-certificates \
      curl \
      file \
      git \
      python3 \
      qemu-user \
      rsync \
      squashfs-tools \
      wget \
      xz-utils \
 && rm -rf /var/lib/apt/lists/*
