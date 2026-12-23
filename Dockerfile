FROM alpine:latest

RUN apk add --no-cache \
    bash \
    binutils \
    coreutils \
    diffutils \
    git \
    make \
    && git config --system --add safe.directory '*'
