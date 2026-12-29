# Load test for the demo

Plays the demo's server on Fly.io (one shared core, 256 MB) in a container, with its processor
limit: full speed while saved-up time lasts, then 5 ms in every 80. Visitors act like the web
app: they open the page, follow the live updates, and connect again.

**Never point it at the live demo.** It only starts containers of its own.

It needs Linux, Zig 0.17.1, pkg-config, the libcurl development headers, Docker, root, and 4 cores, of which the server gets the first. In `demo/`:

```sh
docker build -t boardie-demo .
./load/build /tmp/load
ulimit -n 20000
sudo taskset -c 1-3 /tmp/load -image boardie-demo -visitors 200,1000 -idle 10s
```

- `-balance 0`: no saved-up processor time.
- `-reset`: also the hourly reset, with everybody connected. It waits up to 5 minutes for it.
- `-stalled 300`: also this many who ask for a large card and never take the answer.

For another server, use an image where that server takes the place of
`boardie`. Keep the demo's program the same, or the numbers can't be compared.

The build runs the unit tests. Use `-h` to see the options and `-json` for a JSON record after each step. The benchmark needs access to the host’s Docker cgroups to adjust the CPU quota. It removes its own container on exit. If the name `boardie-load` is already taken, Docker will refuse to start a new run.
