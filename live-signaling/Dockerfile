FROM golang:1.23-alpine AS build
WORKDIR /src
COPY go.mod go.sum ./
RUN go mod download
COPY . .
RUN CGO_ENABLED=0 go build -o /live-signaling .

FROM alpine:3.21
RUN apk add --no-cache ca-certificates
COPY --from=build /live-signaling /usr/local/bin/live-signaling
ENV PORT=8080
EXPOSE 8080
ENTRYPOINT ["/usr/local/bin/live-signaling"]
