# syntax=docker/dockerfile:1.29@sha256:572cebbc2b15e6f84c077742952674889cb63cd5e9b80abdffcbe587b6f19183
# The program of the demo, on top of the published Boardie image.
ARG BOARDIE=0.14.0
FROM golang:1.27.5@sha256:3e9fdd830830e9c6005d172aefd8a14aa1fd193c9975c6cb244b7810173f6d1a AS demo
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
