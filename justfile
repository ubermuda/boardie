commit := `git rev-parse HEAD`
version := `scripts/version`
go := `scripts/image server`
export BOARDIE_GO_IMAGE := go

# List the commands
default:
    @just --list

# Run all web and Go checks, or select web, code, server, sqlite, or speed
check *parts:
    scripts/check {{parts}}

# Rebuild the files made from the database queries; edit web/openapi.json by hand
generate:
    docker run --rm -v "$PWD":/src -w /src "$(scripts/image sqlc)" generate

# Look for known vulnerabilities, here and in the last published version. Runs every week on GitHub
vulnerabilities *part:
    scripts/vulnerabilities {{part}}

# Run Go tests, for example: just test ./internal/app -run TestAgents
test *args="./...":
    scripts/go test {{args}}

# Put a server under load, for example: just load short --against last. See load/README.md
load *args:
    scripts/servers load/run.mjs {{args}}

# Send random and broken input to a server, for example: just fuzz both --seconds 300. See fuzz/README.md
fuzz *args:
    scripts/servers fuzz/run.mjs {{args}}

# Give random text to the functions that read it, without a server
fuzz-code seconds="20":
    cd web && ([ -d node_modules ] || npm ci --no-audit --no-fund) && FUZZ_SEED=$(date +%s) FUZZ_ROUNDS=5000 npx vitest run src/fuzz.test.ts
    scripts/go test ./internal/boards -run '^$' -fuzz '^FuzzExcerpt$' -fuzztime {{seconds}}s
    scripts/go test ./internal/boards -run '^$' -fuzz '^FuzzCode$' -fuzztime {{seconds}}s

# Build the web app into the server
web:
    cd web && ([ -d node_modules ] || npm ci --no-audit --no-fund) && npm run -s build
    git archive --prefix=boardie/ -o internal/web/dist/source.tar.gz HEAD
    scripts/go run ./scripts/notices -web -o internal/web/dist/licenses.txt ./cmd/boardie

# Run the retained Go server with a database at http://localhost:8090
dev: web
    docker compose -f compose.dev.yaml up -d
    docker compose -f compose.dev.yaml restart app
    docker compose -f compose.dev.yaml logs -f app

# Delete everything in the app at http://localhost:8090 and open it on the first-time setup
[confirm("Delete all boards, files, connections and the account at http://localhost:8090? (y/N)")]
start-over: web
    docker compose -f compose.dev.yaml down -v
    docker compose -f compose.dev.yaml up -d
    @for i in $(seq 90); do curl -sf -o /dev/null http://localhost:8090/ && echo "Ready: http://localhost:8090" && exit; sleep 1; done; echo "It didn't start"; exit 1

# Build the retained Go server for comparison in bin/boardie, with the web app inside
build version=version: web
    docker run --rm -v "$PWD":/src -w /src -v boardie-gomod:/go/pkg/mod -v boardie-gocache:/root/.cache/go-build -e CGO_ENABLED=0 \
        -e GOOS={{ if os() == "macos" { "darwin" } else { os() } }} -e GOARCH={{ if arch() == "aarch64" { "arm64" } else { "amd64" } }} \
        {{go}} go build -trimpath -buildvcs=false -ldflags "-s -w -X github.com/ubermuda/boardie/internal/build.Version={{version}} -X github.com/ubermuda/boardie/internal/build.Commit={{commit}}" -o bin/boardie ./cmd/boardie

# Make the admin page for a hosted beta in bin/admin, see cmd/admin/README.md
admin goos=(if os() == "macos" { "darwin" } else { os() }) goarch=(if arch() == "aarch64" { "arm64" } else { "amd64" }):
    docker run --rm -v "$PWD":/src -w /src -v boardie-gomod:/go/pkg/mod -v boardie-gocache:/root/.cache/go-build -e CGO_ENABLED=0 -e GOOS={{goos}} -e GOARCH={{goarch}} \
        {{go}} go build -trimpath -buildvcs=false -ldflags "-s -w -X github.com/ubermuda/boardie/internal/build.Version={{version}} -X github.com/ubermuda/boardie/internal/build.Commit={{commit}}" -o bin/admin ./cmd/admin

# Build the command line tool for this computer and put it in ~/.local/bin
install-cli to="~/.local/bin" version=version:
    docker run --rm -v "$PWD":/src -w /src -v boardie-gomod:/go/pkg/mod -v boardie-gocache:/root/.cache/go-build -e CGO_ENABLED=0 \
        -e GOOS={{ if os() == "macos" { "darwin" } else { os() } }} -e GOARCH={{ if arch() == "aarch64" { "arm64" } else { "amd64" } }} \
        {{go}} go build -trimpath -buildvcs=false -ldflags "-s -w -X github.com/ubermuda/boardie/internal/build.Version={{version}} -X github.com/ubermuda/boardie/internal/build.Commit={{commit}}" -o bin/cli/boardie ./cmd/cli
    mkdir -p {{to}}
    install -m 755 bin/cli/boardie {{to}}/boardie
    @echo "Installed. Next: boardie login http://localhost:8090"

# Try the install, backup and restore on a copy, takes about 30 seconds
check-install:
    scripts/check-install
