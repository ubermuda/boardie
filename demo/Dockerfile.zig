# syntax=docker/dockerfile:1.29@sha256:572cebbc2b15e6f84c077742952674889cb63cd5e9b80abdffcbe587b6f19183
# The demo with the server in Zig, which has no published image yet. It's built from the branch zig-server:
#   fly deploy --ha=false --dockerfile Dockerfile.zig
ARG COMMIT=fc2118c1e673c923c6d2b3f72b3e3ecd9966ccca
FROM scratch AS source
ARG COMMIT
ADD https://github.com/ubermuda/boardie.git#${COMMIT} /

FROM node:26-alpine@sha256:5f34ae846dc28d3666d2929d94301a3cf79ca946c36f467525ee869dfb171e33 AS web
COPY --from=source / /src
WORKDIR /src/web
RUN npm ci --no-audit --no-fund && npm run -s build

FROM golang:1.27.5@sha256:3e9fdd830830e9c6005d172aefd8a14aa1fd193c9975c6cb244b7810173f6d1a AS go
COPY --from=source / /src
WORKDIR /src
COPY --from=web /src/web/node_modules web/node_modules
COPY --from=web /src/internal/web/dist internal/web/dist
RUN go run ./scripts/notices -web -o internal/web/dist/licenses.txt ./cmd/boardie
WORKDIR /demo
COPY go.mod go.sum ./
RUN go mod download
COPY . .
RUN CGO_ENABLED=0 go build -trimpath -ldflags "-s -w" -o /demo/demo .

# The compiler, as the Zig project publishes it for Python.
FROM alpine:3.25@sha256:deacde40308b959536d03736c06b3d40e090189155a25fe244ec5c606cf9dc2e AS compiler
ADD --checksum=sha256:ea6cc5d87b033cf0aedfbc8f9549a908cae6c50ac31f1698188fa48a74524b54 https://files.pythonhosted.org/packages/59/e3/2a34676370a11c36b7cd04ffb2439c1089c0530cf4b01408c77cf7f8d9c3/ziglang-0.17.1-py3-none-manylinux_2_12_x86_64.manylinux2010_x86_64.musllinux_1_1_x86_64.whl /zig.zip
RUN unzip -q /zig.zip -d /zig && chmod +x /zig/ziglang/zig

FROM golang:1.27.5@sha256:3e9fdd830830e9c6005d172aefd8a14aa1fd193c9975c6cb244b7810173f6d1a AS zig
ARG COMMIT
COPY --from=compiler /zig /zig
COPY --from=source / /src
COPY --from=go /src/internal/web/dist /src/internal/web/dist
WORKDIR /src/experiments/languages/zig
RUN ./libraries && /zig/ziglang/zig build -Doptimize=safe -Dtarget=x86_64-linux-musl -Dweb=/src/internal/web/dist -Dversion=0.21.1+72 -Dcommit=$COMMIT -p /out

FROM alpine:3.25@sha256:deacde40308b959536d03736c06b3d40e090189155a25fe244ec5c606cf9dc2e
COPY --from=zig /out/bin/boardie /usr/local/bin/boardie
COPY --from=go /demo/demo /usr/local/bin/demo
# A wrong index must end the program, and not read what is somebody else's.
RUN boardie version && ! boardie version | grep "without safety checks" && mkdir /data
# A new Fly.io disk belongs to root. The program gives it to Boardie's own user, and goes on
# as that user before it does anything else.
USER 0
ENV GOMEMLIMIT=60MiB
ENTRYPOINT ["demo"]
