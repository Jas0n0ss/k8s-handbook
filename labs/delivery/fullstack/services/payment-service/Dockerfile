# syntax=docker/dockerfile:1.7
FROM golang:1.26-alpine AS build
WORKDIR /src
COPY go.mod go.sum ./
RUN go mod download
COPY . .
RUN CGO_ENABLED=0 GOOS=linux go build -trimpath -ldflags="-s -w" -o /out/payment-service .

FROM gcr.io/distroless/static-debian12:nonroot
WORKDIR /
COPY --from=build /out/payment-service /payment-service
USER 65532:65532
EXPOSE 8080
ENTRYPOINT ["/payment-service"]
