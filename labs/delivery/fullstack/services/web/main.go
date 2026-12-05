package main

import (
	"context"
	"embed"
	"io/fs"
	"log/slog"
	"net/http"
	"net/http/httputil"
	"net/url"
	"os"
	"os/signal"
	"syscall"
	"time"

	"github.com/prometheus/client_golang/prometheus/promhttp"
	"go.opentelemetry.io/contrib/instrumentation/net/http/otelhttp"
	"go.opentelemetry.io/otel"
	"go.opentelemetry.io/otel/exporters/otlp/otlptrace/otlptracehttp"
	"go.opentelemetry.io/otel/propagation"
	"go.opentelemetry.io/otel/sdk/resource"
	sdktrace "go.opentelemetry.io/otel/sdk/trace"
	semconv "go.opentelemetry.io/otel/semconv/v1.30.0"
)

//go:embed static
var static embed.FS

func main() {
	log := slog.New(slog.NewJSONHandler(os.Stdout, nil))
	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGINT, syscall.SIGTERM)
	defer stop()

	shutdownTracer := initTracer(ctx, log)
	defer shutdownTracer()

	// 浏览器始终访问同源 /api，由 web 代理到订单服务；
	// 这样灰度、重试、mTLS 都发生在网格内，不需要在页面上做跨域。
	target := env("ORDER_SERVICE_URL", "http://order-service:8080")
	orderURL, err := url.Parse(target)
	if err != nil {
		log.Error("invalid ORDER_SERVICE_URL", "url", target, "err", err)
		os.Exit(1)
	}
	proxy := httputil.NewSingleHostReverseProxy(orderURL)
	// 给反向代理加 OTel Transport：把 traceparent 继续传给 order-service。
	proxy.Transport = otelhttp.NewTransport(http.DefaultTransport)
	proxy.ErrorHandler = func(w http.ResponseWriter, r *http.Request, err error) {
		log.Warn("order proxy failed", "path", r.URL.Path, "err", err)
		http.Error(w, `{"error":"order service unavailable"}`, http.StatusBadGateway)
	}

	mux := http.NewServeMux()
	mux.Handle("GET /metrics", promhttp.Handler())
	mux.Handle("/api/", proxy)
	mux.HandleFunc("GET /healthz", func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(http.StatusOK)
		_, _ = w.Write([]byte("ok"))
	})
	mux.HandleFunc("GET /readyz", func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(http.StatusOK)
		_, _ = w.Write([]byte("ready"))
	})
	sub, err := fs.Sub(static, "static")
	if err != nil {
		log.Error("embed sub failed", "err", err)
		os.Exit(1)
	}
	mux.Handle("/", http.FileServer(http.FS(sub)))

	srv := &http.Server{
		Addr:              ":" + env("PORT", "8080"),
		Handler:           otelhttp.NewHandler(mux, "web"),
		ReadHeaderTimeout: 5 * time.Second,
	}
	log.Info("web listening", "addr", srv.Addr, "orderService", target)
	go func() {
		if err := srv.ListenAndServe(); err != nil && err != http.ErrServerClosed {
			log.Error("web exited", "err", err)
		}
	}()

	<-ctx.Done()
	shutdownCtx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	if err := srv.Shutdown(shutdownCtx); err != nil {
		log.Warn("web shutdown failed", "err", err)
	}
}

// initTracer 与 payment-service 保持一致：OTLP/HTTP、W3C TraceContext。
// endpoint 为空时仍设置传播器，便于本地只验证 header 链路。
func initTracer(ctx context.Context, log *slog.Logger) func() {
	otel.SetTextMapPropagator(propagation.NewCompositeTextMapPropagator(
		propagation.TraceContext{}, propagation.Baggage{},
	))
	endpoint := os.Getenv("OTEL_EXPORTER_OTLP_ENDPOINT")
	if endpoint == "" {
		return func() {}
	}
	exp, err := otlptracehttp.New(ctx, otlptracehttp.WithInsecure())
	if err != nil {
		log.Warn("otlp exporter init failed", "err", err)
		return func() {}
	}
	res, _ := resource.Merge(resource.Default(), resource.NewWithAttributes(
		semconv.SchemaURL,
		semconv.ServiceName(env("OTEL_SERVICE_NAME", "web")),
		semconv.ServiceVersion(env("APP_VERSION", "dev")),
		semconv.K8SPodName(env("POD_NAME", "")),
	))
	tp := sdktrace.NewTracerProvider(
		sdktrace.WithBatcher(exp, sdktrace.WithBatchTimeout(2*time.Second)),
		sdktrace.WithResource(res),
	)
	otel.SetTracerProvider(tp)
	return func() {
		shutdownCtx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		defer cancel()
		if err := tp.Shutdown(shutdownCtx); err != nil {
			log.Warn("tracer shutdown failed", "err", err)
		}
	}
}

func env(k, def string) string {
	if v := os.Getenv(k); v != "" {
		return v
	}
	return def
}
