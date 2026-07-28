FROM crystallang/crystal:1.21.0-alpine AS build

WORKDIR /source
COPY shard.yml ./
COPY src ./src
RUN mkdir -p /out && crystal build src/server.cr \
    --output /out/dual-write-gap-lab \
    --release \
    --no-debug \
    --static

FROM alpine:3.23.3

RUN addgroup -S lab \
    && adduser -S -G lab -h /app lab

WORKDIR /app
COPY --from=build --chown=lab:lab /out/dual-write-gap-lab ./
COPY --chown=lab:lab public ./public

ENV HOST=0.0.0.0
ENV PORT=8080
EXPOSE 8080

USER lab

HEALTHCHECK --interval=5s --timeout=3s --start-period=3s --retries=12 \
  CMD ["/app/dual-write-gap-lab", "--healthcheck"]

ENTRYPOINT ["/app/dual-write-gap-lab"]
