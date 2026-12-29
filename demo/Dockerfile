# syntax=docker/dockerfile:1.29@sha256:572cebbc2b15e6f84c077742952674889cb63cd5e9b80abdffcbe587b6f19183
# The program of the demo, on top of the published Boardie image.
ARG BOARDIE=0.24.0
FROM alpine:3.24@sha256:f59abe656b692d901e184be3445e084786602108599d2a51d229c0f5a48c71bf AS compiler
ARG TARGETARCH
# Keep the compiler and checksums in sync with the server Dockerfile.
RUN case $TARGETARCH in \
	amd64) wheel=59/e3/2a34676370a11c36b7cd04ffb2439c1089c0530cf4b01408c77cf7f8d9c3/ziglang-0.17.1-py3-none-manylinux_2_12_x86_64.manylinux2010_x86_64.musllinux_1_1_x86_64.whl \
		sum=ea6cc5d87b033cf0aedfbc8f9549a908cae6c50ac31f1698188fa48a74524b54 ;; \
	arm64) wheel=91/72/bb7c4f098ba3e535fa2ebefd9f26327ba63fb0672562959255cb5dd37aff/ziglang-0.17.1-py3-none-manylinux_2_17_aarch64.manylinux2014_aarch64.musllinux_1_1_aarch64.whl \
		sum=b7c5f02fccd40f89b999ee16a1f5ddced56e6182370f8affe494bcf8a28cf07e ;; \
	*) echo "There is no Zig here for $TARGETARCH" >&2; exit 1 ;; esac \
	&& wget -q -O /zig.whl "https://files.pythonhosted.org/packages/$wheel" && echo "$sum  /zig.whl" | sha256sum -c && unzip -q /zig.whl -d /zig && rm /zig.whl && chmod +x /zig/ziglang/zig
RUN apk add --no-cache musl-dev zlib-dev zlib-static
ENV PATH=/zig/ziglang:$PATH
WORKDIR /src
COPY system.h ./

FROM compiler AS demo
COPY *.zig demo.css demo.js board.json build ./
RUN ./build

FROM ghcr.io/ubermuda/boardie:${BOARDIE}
COPY --from=demo /demo /usr/local/bin/demo
# A new Fly.io disk belongs to root. The program gives it to Boardie's own user, and goes on
# as that user before it does anything else.
USER 0
HEALTHCHECK NONE
ENTRYPOINT ["demo"]
CMD []
