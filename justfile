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
