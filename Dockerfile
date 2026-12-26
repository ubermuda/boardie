# syntax=docker/dockerfile:1.29@sha256:572cebbc2b15e6f84c077742952674889cb63cd5e9b80abdffcbe587b6f19183
FROM --platform=$BUILDPLATFORM node:26-alpine@sha256:5f34ae846dc28d3666d2929d94301a3cf79ca946c36f467525ee869dfb171e33 AS web
WORKDIR /src/web
COPY web/package.json web/package-lock.json ./
RUN --mount=type=cache,target=/root/.npm npm ci --no-audit --no-fund
COPY web .
COPY docs/images/bird.svg docs/images/bird-dark.svg /src/docs/images/
RUN npm run -s build

FROM --platform=$BUILDPLATFORM golang:1.27.5@sha256:3e9fdd830830e9c6005d172aefd8a14aa1fd193c9975c6cb244b7810173f6d1a AS server
ARG TARGETOS TARGETARCH VERSION=dev COMMIT
WORKDIR /src
COPY go.mod go.sum ./
RUN --mount=type=cache,target=/go/pkg/mod go mod download
COPY . .
# The license asks to offer the source of the running version, changes included.
RUN tar czf /tmp/source.tar.gz --transform 's,^\.,boardie,' . && mv /tmp/source.tar.gz internal/web/dist/
COPY --from=web /src/internal/web/dist internal/web/dist
RUN --mount=type=cache,target=/go/pkg/mod --mount=type=cache,target=/root/.cache/go-build --mount=type=bind,from=web,source=/src/web/node_modules,target=web/node_modules \
	go run ./scripts/notices -web -o internal/web/dist/licenses.txt ./cmd/boardie
RUN --mount=type=cache,target=/go/pkg/mod --mount=type=cache,target=/root/.cache/go-build \
	CGO_ENABLED=0 GOOS=$TARGETOS GOARCH=$TARGETARCH go build -trimpath -buildvcs=false -ldflags "-s -w -X github.com/ubermuda/boardie/internal/build.Version=$VERSION -X github.com/ubermuda/boardie/internal/build.Commit=$COMMIT" -o /out/boardie ./cmd/boardie
RUN mkdir -p /out/data/files /out/data/db

FROM gcr.io/distroless/static-debian13:nonroot@sha256:8ce6dd87e9823c5b48dcfb2c8604714ccb351ce59607327bcc4957448da279b5
COPY --from=server /out/boardie /usr/local/bin/boardie
COPY --from=server /src/internal/web/dist/licenses.txt /usr/share/doc/boardie/licenses.txt
COPY --from=server --chown=65532:65532 /out/data /data
# Gives memory back sooner, to stay small on small servers.
ENV GOMEMLIMIT=32MiB
VOLUME /data/files
EXPOSE 8080
HEALTHCHECK --interval=30s --timeout=6s --start-period=40s --start-interval=1s CMD ["boardie", "health"]
ENTRYPOINT ["boardie"]
CMD ["serve"]
