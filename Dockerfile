# syntax=docker/dockerfile:1.29@sha256:572cebbc2b15e6f84c077742952674889cb63cd5e9b80abdffcbe587b6f19183
FROM --platform=$BUILDPLATFORM node:26-alpine@sha256:5f34ae846dc28d3666d2929d94301a3cf79ca946c36f467525ee869dfb171e33 AS web
WORKDIR /src/web
COPY web/package.json web/package-lock.json ./
RUN --mount=type=cache,target=/root/.npm npm ci --no-audit --no-fund
COPY web .
COPY docs/images/bird.svg docs/images/bird-dark.svg /src/docs/images/
RUN npm run -s build

FROM --platform=$BUILDPLATFORM alpine:3.24@sha256:f59abe656b692d901e184be3445e084786602108599d2a51d229c0f5a48c71bf AS zig

FROM zig AS tools
RUN apk add --no-cache curl tar

# Build the notices while the other stages prepare the C libraries and runtime.
FROM tools AS compiler
ARG BUILDARCH
# The Zig project also publishes on PyPI, and those files never change. Also in scripts/servers.mjs.
RUN case $BUILDARCH in \
	amd64) wheel=59/e3/2a34676370a11c36b7cd04ffb2439c1089c0530cf4b01408c77cf7f8d9c3/ziglang-0.17.1-py3-none-manylinux_2_12_x86_64.manylinux2010_x86_64.musllinux_1_1_x86_64.whl \
		sum=ea6cc5d87b033cf0aedfbc8f9549a908cae6c50ac31f1698188fa48a74524b54 ;; \
	arm64) wheel=91/72/bb7c4f098ba3e535fa2ebefd9f26327ba63fb0672562959255cb5dd37aff/ziglang-0.17.1-py3-none-manylinux_2_17_aarch64.manylinux2014_aarch64.musllinux_1_1_aarch64.whl \
		sum=b7c5f02fccd40f89b999ee16a1f5ddced56e6182370f8affe494bcf8a28cf07e ;; \
	*) echo "There is no Zig here for $BUILDARCH" >&2; exit 1 ;; esac \
	&& curl -fsSL -o /zig.whl "https://files.pythonhosted.org/packages/$wheel" && echo "$sum  /zig.whl" | sha256sum -c && unzip -q /zig.whl -d /zig && rm /zig.whl && chmod +x /zig/ziglang/zig
WORKDIR /src
COPY scripts/notices scripts/notices
RUN --mount=type=cache,id=boardie-notices,target=/root/.cache/zig \
    /zig/ziglang/zig build-exe scripts/notices/main.zig -lc -femit-bin=/tmp/notices
RUN --mount=type=bind,from=web,source=/src/web,target=web /tmp/notices -web -o /tmp/licenses.txt

FROM zig AS runtime
ARG TARGETARCH
# What the server needs at runtime, for the other kind of processor too: nothing of it is started here.
RUN case $TARGETARCH in amd64) arch=x86_64 ;; arm64) arch=aarch64 ;; *) exit 1 ;; esac \
	&& mkdir -p /out/etc && cp -r /etc/apk /out/etc/ && cp /usr/share/apk/keys/$arch/* /out/etc/apk/keys/ \
	&& apk add --root /out --initdb --arch $arch --no-cache --no-scripts musl libpq ca-certificates-bundle \
	&& mkdir -p /out/data/files /out/data/db /out/tmp && chmod 1777 /out/tmp \
	&& echo 'nonroot:x:65532:65532:nonroot:/:/sbin/nologin' >/out/etc/passwd && echo 'nonroot:x:65532:' >/out/etc/group

FROM tools AS build
WORKDIR /src/server
COPY server/libraries .
RUN sh ./libraries /libraries
COPY . /src
WORKDIR /src
# Offer exactly the sources of this build, including local changes.
RUN tar czf /tmp/source.tar.gz --transform 's,^\.,boardie,' . && mv /tmp/source.tar.gz internal/web/dist/
COPY --from=web /src/internal/web/dist internal/web/dist
COPY --from=compiler /tmp/licenses.txt internal/web/dist/licenses.txt
WORKDIR /src/server
ARG TARGETARCH VERSION=dev COMMIT
# With safety checks: a wrong index ends the program, and doesn't read what is somebody else's.
RUN --mount=type=bind,from=compiler,source=/zig,target=/zig --mount=type=cache,id=boardie-zig-$TARGETARCH,target=/zig-cache \
	case $TARGETARCH in amd64) arch=x86_64 ;; arm64) arch=aarch64 ;; esac \
	&& ZIG_GLOBAL_CACHE_DIR=/zig-cache/global /zig/ziglang/zig build --cache-dir /zig-cache/local -Doptimize=safe -Dtarget=$arch-linux-musl -Dlibraries=/libraries -Dweb=/src/internal/web/dist -Dversion="$VERSION" -Dcommit="$COMMIT" -p /program

FROM scratch
COPY --from=runtime /out/ /
COPY --from=runtime --chown=65532:65532 /out/data /data
COPY --from=build /program/bin/boardie /usr/local/bin/boardie
COPY --from=build /src/internal/web/dist/licenses.txt /usr/share/doc/boardie/licenses.txt
COPY server/licenses-image.txt /usr/share/doc/boardie/licenses-image.txt
ENV PATH=/usr/local/bin
USER 65532:65532
VOLUME /data/files
EXPOSE 8080
HEALTHCHECK --interval=30s --timeout=6s --start-period=40s --start-interval=1s CMD ["boardie", "health"]
ENTRYPOINT ["boardie"]
CMD ["serve"]
