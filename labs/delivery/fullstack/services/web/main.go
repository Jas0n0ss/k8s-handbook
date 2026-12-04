package main

import (
	"embed"
	"io/fs"
	"log/slog"
	"net/http"
	"net/http/httputil"
	"net/url"
	"os"
	"time"

	"github.com/prometheus/client_golang/prometheus/promhttp"
)

//go:embed static
var static embed.FS

func main() {
	log := slog.New(slog.NewJSONHandler(os.Stdout, nil))

	// 浏览器始终访问同源 /api，由 web 代理到订单服务；
	// 这样灰度、重试、mTLS 都发生在网格内，不需要在页面上做跨域。
	target := env("ORDER_SERVICE_URL", "http://order-service:8080")
	orderURL, err := url.Parse(target)
	if err != nil {
		log.Error("invalid ORDER_SERVICE_URL", "url", target, "err", err)
		os.Exit(1)
	}
	proxy := httputil.NewSingleHostReverseProxy(orderURL)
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
		Handler:           mux,
		ReadHeaderTimeout: 5 * time.Second,
	}
	log.Info("web listening", "addr", srv.Addr, "orderService", target)
	if err := srv.ListenAndServe(); err != nil {
		log.Error("web exited", "err", err)
	}
}

func env(k, def string) string {
	if v := os.Getenv(k); v != "" {
		return v
	}
	return def
}
