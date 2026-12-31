FROM ubuntu:24.04
RUN apt-get update && apt-get install -y build-essential zlib1g-dev curl ca-certificates \
    && rm -rf /var/lib/apt/lists/*
RUN mkdir /opt/graalvm && curl -fsSL \
    https://github.com/graalvm/graalvm-ce-builds/releases/download/jdk-25.0.2/graalvm-community-jdk-25.0.2_linux-x64_bin.tar.gz \
    | tar -xz -C /opt/graalvm --strip-components=1
ENV PATH=/opt/graalvm/bin:$PATH
