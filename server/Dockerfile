# Run these commands from server/. The Zig server as an image. The program is made first, for the kind of Linux that is in the image:
#   zig build -Doptimize=safe -Dtarget=x86_64-linux-musl -Dweb=<path to internal/web/dist> -p out/image
#   docker build -f Dockerfile -t boardie-server out/image/bin
FROM postgres:18-alpine AS postgres
RUN mkdir -p /out/lib /out/data/files /out/data/db && cp $(ldd /usr/local/lib/libpq.so.5 | sed -n 's/.*=> \(\/usr[^ ]*\) .*/\1/p') /usr/local/lib/libpq.so.5 /out/lib/

FROM alpine:3.25
COPY --from=postgres /out/lib/ /usr/lib/
COPY --from=postgres --chown=65532:65532 /out/data /data
COPY boardie /usr/local/bin/boardie
# A wrong index must end the program, and not read what is somebody else's.
RUN boardie version && ! boardie version | grep "without safety checks"
USER 65532
VOLUME /data/files
EXPOSE 8080
HEALTHCHECK --interval=30s --timeout=6s --start-period=40s --start-interval=1s CMD ["boardie", "health"]
ENTRYPOINT ["boardie"]
CMD ["serve"]
