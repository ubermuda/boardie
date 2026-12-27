# Load test for the demo

Plays the demo's server on Fly.io (one shared core, 256 MB) in a container, with its processor
limit: full speed while saved-up time lasts, then 5 ms in every 80. Visitors act like the web
app: they open the page, follow the live updates, and connect again.

**Never point it at the live demo.** It only starts containers of its own.

It needs Linux, Go, Docker, root, and 4 cores, of which the server gets the first. In `demo/`:

```sh
docker build -t boardie-demo .
go build -o /tmp/load ./load
ulimit -n 20000
sudo taskset -c 1-3 /tmp/load -image boardie-demo -visitors 200,1000 -idle 10s
```

- `-balance 0`: no saved-up processor time.
- `-reset`: also the hourly reset, with everybody connected. It waits up to 5 minutes for it.
- `-stalled 300`: also this many who ask for a large card and never take the answer.

For another server, such as the one in Zig, use an image where that server takes the place of
`boardie`. Keep the demo's program the same, or the numbers can't be compared.
