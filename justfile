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
