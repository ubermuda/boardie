# List the commands
default:
    @just --list

# Everything that must pass before a merge
check:
    scripts/check

# Rebuild the files made from the database queries and the API
generate:
    docker run --rm -v "$PWD":/src -w /src sqlc/sqlc:1.32.0 generate
    scripts/go run ./cmd/kanban openapi > web/openapi.json

# Run Go tests, for example: just test ./internal/app -run TestAgents
test *args="./...":
    scripts/go test {{args}}

# Build the web app into the server
web:
    cd web && ([ -d node_modules ] || npm ci --no-audit --no-fund) && npm run -s build

# Run the app with a database at http://localhost:8090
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

# Make one program for this computer in bin/kanban, with the web app inside
build version="dev": web
    git archive --prefix=kanban/ -o internal/web/dist/source.tar.gz HEAD
    docker run --rm -v "$PWD":/src -w /src -v kanban-gomod:/go/pkg/mod -v kanban-gocache:/root/.cache/go-build -e CGO_ENABLED=0 \
        -e GOOS={{ if os() == "macos" { "darwin" } else { os() } }} -e GOARCH={{ if arch() == "aarch64" { "arm64" } else { "amd64" } }} \
        golang:1.27.5 go build -trimpath -buildvcs=false -ldflags "-s -w -X main.version={{version}}" -o bin/kanban ./cmd/kanban

# Build the command line tool for this computer and put it in ~/.local/bin
install-cli to="~/.local/bin" version="dev":
    docker run --rm -v "$PWD":/src -w /src -v kanban-gomod:/go/pkg/mod -v kanban-gocache:/root/.cache/go-build -e CGO_ENABLED=0 \
        -e GOOS={{ if os() == "macos" { "darwin" } else { os() } }} -e GOARCH={{ if arch() == "aarch64" { "arm64" } else { "amd64" } }} \
        golang:1.27.5 go build -trimpath -buildvcs=false -ldflags "-s -w -X main.version={{version}}" -o bin/cli/kanban ./cmd/cli
    mkdir -p {{to}}
    install -m 755 bin/cli/kanban {{to}}/kanban
    @echo "Installed. Next: kanban login http://localhost:8090"

# Try the install, backup and restore on a copy, takes about 30 seconds
check-install:
    scripts/check-install
