# syntax=docker/dockerfile:1
# The program of the demo, on top of the published Boardie image.
ARG BOARDIE=0.12.1
FROM golang:1.27.5 AS demo
WORKDIR /src
COPY go.mod go.sum ./
RUN go mod download
COPY . .
RUN CGO_ENABLED=0 go build -trimpath -ldflags "-s -w" -o /demo .

FROM ghcr.io/ubermuda/boardie:${BOARDIE}
COPY --from=demo /demo /usr/local/bin/demo
# A new Fly.io disk belongs to root. The program gives it to Boardie's own user, and goes on
# as that user before it does anything else.
USER 0
ENV GOMEMLIMIT=60MiB
HEALTHCHECK NONE
ENTRYPOINT ["demo"]
CMD []
