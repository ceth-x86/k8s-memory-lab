FROM golang:1.26-alpine AS build
WORKDIR /src
COPY go.mod main.go ./
RUN CGO_ENABLED=0 go build -trimpath -ldflags='-s -w' -o /out/memory-lab .

FROM alpine:3.23
RUN addgroup -S lab && adduser -S -G lab -u 10001 lab && mkdir /data && chown 10001:10001 /data
COPY --from=build /out/memory-lab /usr/local/bin/memory-lab
USER 10001:10001
ENTRYPOINT ["/usr/local/bin/memory-lab"]
