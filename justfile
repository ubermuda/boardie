commit := `git rev-parse HEAD`
version := `scripts/version`
# List the commands
default:
    @just --list

# Run web and static checks, or select web or code
check *parts:
    scripts/check {{parts}}

# Look for known vulnerabilities, here and in the last published version. Runs every week on GitHub
vulnerabilities *part:
    scripts/vulnerabilities {{part}}

# Run the Zig server tests, or select parts such as own, sqlite, postgres, or broken
test *parts:
    scripts/servers scripts/check-zig.mjs {{parts}}

# Test and compile the Zig CLI
test-cli:
    scripts/servers scripts/cli.mjs check

# Run the admin suite on SQLite and PostgreSQL
test-admin:
    scripts/servers scripts/admin.mjs test

# Compile the demo and run its Zig tests
test-demo:
    docker run --rm -v "$PWD/demo:/src" -v boardie-demo-zig:/root/.cache/zig "$(docker build -q --target compiler demo)" ./build

# Put a server under load, for example: just load short --against last. See load/README.md
load *args:
    scripts/servers load/run.mjs {{args}}

# Send random and broken input to a server, for example: just fuzz both --seconds 300. See fuzz/README.md
fuzz *args:
    scripts/servers fuzz/run.mjs {{args}}

# Give random text to the functions that read it, without a server
fuzz-code seconds="20":
    cd web && ([ -d node_modules ] || npm ci --no-audit --no-fund) && FUZZ_SEED=$(date +%s) FUZZ_ROUNDS=5000 npx vitest run src/fuzz.test.ts
    scripts/servers scripts/fuzz-rules.mjs {{seconds}}

# Build the web app into the server
web:
    cd web && ([ -d node_modules ] || npm ci --no-audit --no-fund) && npm run -s build
    git archive --prefix=boardie/ -o internal/web/dist/source.tar.gz HEAD
    scripts/servers scripts/static.mjs --write

# Run the Zig server in Docker at http://localhost:8090
dev: build
    docker compose -f compose.dev.yaml up -d
    docker compose -f compose.dev.yaml restart app
    docker compose -f compose.dev.yaml logs -f app

# Delete everything in the app at http://localhost:8090 and open it on the first-time setup
[confirm("Delete all boards, files, connections and the account at http://localhost:8090? (y/N)")]
start-over: build
    docker compose -f compose.dev.yaml down -v
    docker compose -f compose.dev.yaml up -d
    @for i in $(seq 90); do curl -sf -o /dev/null http://localhost:8090/ && echo "Ready: http://localhost:8090" && exit; sleep 1; done; echo "It didn't start"; exit 1

# Build the Linux server image with the web app inside
build version=version:
    docker build --build-arg VERSION={{version}} --build-arg COMMIT={{commit}} -t boardie:dev .

# Make the admin page for a hosted beta in bin/admin, see cmd/admin/README.md
admin system=(if os() == "macos" { "darwin" } else { os() }) cpu=(if arch() == "aarch64" { "arm64" } else { "amd64" }):
    scripts/servers scripts/admin.mjs build {{system}} {{cpu}} {{version}} {{commit}}

# Build the command line tool for this computer and put it in ~/.local/bin
install-cli to="~/.local/bin" version=version:
    scripts/servers scripts/cli.mjs install {{arch()}}-{{if os() == "linux" { "linux-musl" } else { os() }}} "{{version}}" "{{commit}}"
    mkdir -p {{to}}
    install -m 755 bin/cli/bin/boardie{{if os() == "windows" { ".exe" } else { "" }}} {{to}}/boardie{{if os() == "windows" { ".exe" } else { "" }}}
    @echo "Installed. Next: boardie login http://localhost:8090"

# Try the install, backup and restore on a copy, takes about 30 seconds
check-install:
    scripts/check-install
