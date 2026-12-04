package main

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"log/slog"
	"math"
	mrand "math/rand/v2"
	"net/http"
	"os"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/prometheus/client_golang/prometheus"
	"github.com/prometheus/client_golang/prometheus/promhttp"
	"github.com/redis/go-redis/v9"
	"go.opentelemetry.io/contrib/instrumentation/net/http/otelhttp"
)

// chargeRequest 是下单服务调用扣款接口的请求体。
type chargeRequest struct {
	OrderID  string  `json:"orderId"`
	Amount   float64 `json:"amount"`
	Currency string  `json:"currency"`
}

type chargeResponse struct {
	Status    string  `json:"status"`
	OrderID   string  `json:"orderId"`
	TxID      string  `json:"txId,omitempty"`
	Amount    float64 `json:"amount"`
	Currency  string  `json:"currency"`
	Duplicate bool    `json:"duplicate,omitempty"`
	Reason    string  `json:"reason,omitempty"`
}

type config struct {
	maxAmount float64
	currency  string
	failRate  float64
	redisAddr string
	redisPass string
}

type server struct {
	cfg    config
	log    *slog.Logger
	redis  *redis.Client
	memory sync.Map // Redis 不可用时的降级幂等表
}

var (
	chargesTotal = prometheus.NewCounterVec(prometheus.CounterOpts{
		Name: "payment_charges_total",
		Help: "Total charge attempts by result.",
	}, []string{"result"})
	chargeLatency = prometheus.NewHistogram(prometheus.HistogramOpts{
		Name:    "payment_charge_duration_seconds",
		Help:    "Charge handler latency.",
		Buckets: []float64{0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1, 2.5},
	})
	redisUp = prometheus.NewGauge(prometheus.GaugeOpts{
		Name: "payment_redis_up",
		Help: "1 when the idempotency store is reachable.",
	})
)

func init() {
	prometheus.MustRegister(chargesTotal, chargeLatency, redisUp)
}

func main() {
	logger := slog.New(slog.NewJSONHandler(os.Stdout, &slog.HandlerOptions{Level: slog.LevelInfo}))
	slog.SetDefault(logger)

	ctx, stop := signalContext()
	defer stop()

	cfg := config{
		maxAmount: envFloat("PAYMENT_MAX_AMOUNT", 100000),
		currency:  envString("PAYMENT_CURRENCY", "CNY"),
		failRate:  envFloat("CHAOS_FAIL_RATE", 0),
		redisAddr: envString("REDIS_ADDR", ""),
		redisPass: envString("REDIS_PASSWORD", ""),
	}

	// Nacos 上的配置优先于环境变量，改配置不需要重新发版。
	nacosBase := envString("NACOS_ADDR", "")
	namespace := envString("NACOS_NAMESPACE", "shop")
	if nacosBase != "" {
		if err := fetchNacosConfig(ctx, nacosBase, namespace, "payment-service.properties", func(k, v string) {
			switch k {
			case "payment.max_amount":
				if f, err := strconv.ParseFloat(v, 64); err == nil {
					cfg.maxAmount = f
				}
			case "payment.currency":
				cfg.currency = v
			case "payment.chaos_fail_rate":
				if f, err := strconv.ParseFloat(v, 64); err == nil {
					cfg.failRate = f
				}
			}
		}); err != nil {
			logger.Warn("nacos config unavailable, using defaults", "err", err)
		}
	}

	var rdb *redis.Client
	if cfg.redisAddr != "" {
		rdb = redis.NewClient(&redis.Options{Addr: cfg.redisAddr, Password: cfg.redisPass})
		pingCtx, cancel := context.WithTimeout(ctx, 2*time.Second)
		if err := rdb.Ping(pingCtx).Err(); err != nil {
			logger.Warn("redis unavailable, falling back to in-memory idempotency", "err", err)
			redisUp.Set(0)
		} else {
			redisUp.Set(1)
		}
		cancel()
	}

	s := &server{cfg: cfg, log: logger, redis: rdb}

	mux := http.NewServeMux()
	mux.HandleFunc("POST /charge", s.handleCharge)
	mux.HandleFunc("GET /healthz", func(w http.ResponseWriter, r *http.Request) {
		writeJSON(w, http.StatusOK, map[string]string{"status": "ok"})
	})
	mux.HandleFunc("GET /readyz", func(w http.ResponseWriter, r *http.Request) {
		writeJSON(w, http.StatusOK, map[string]string{"status": "ready"})
	})
	mux.Handle("GET /metrics", promhttp.Handler())

	handler := otelhttp.NewHandler(mux, "payment-service")

	srv := &http.Server{
		Addr:              ":" + envString("PORT", "8080"),
		Handler:           handler,
		ReadHeaderTimeout: 5 * time.Second,
	}

	if nacosBase != "" {
		reg := nacosRegistration{
			BaseURL:   nacosBase,
			Namespace: namespace,
			Service:   "payment-service",
			IP:        envString("POD_IP", "127.0.0.1"),
			Port:      envInt("PORT", 8080),
			Metadata:  map[string]string{"version": envString("APP_VERSION", "dev"), "language": "go"},
		}
		if err := reg.Register(ctx); err != nil {
			logger.Warn("nacos registration failed", "err", err)
		} else {
			go reg.Heartbeat(ctx, 5*time.Second)
		}
		defer reg.Deregister(context.Background())
	}

	shutdownTracer := initTracer(ctx, logger)
	defer shutdownTracer()

	go func() {
		logger.Info("payment-service listening", "addr", srv.Addr, "maxAmount", cfg.maxAmount, "failRate", cfg.failRate)
		if err := srv.ListenAndServe(); err != nil && !errors.Is(err, http.ErrServerClosed) {
			logger.Error("server failed", "err", err)
			stop()
		}
	}()

	<-ctx.Done()
	shutdownCtx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	_ = srv.Shutdown(shutdownCtx)
	logger.Info("payment-service stopped")
}

func (s *server) handleCharge(w http.ResponseWriter, r *http.Request) {
	start := time.Now()
	defer func() { chargeLatency.Observe(time.Since(start).Seconds()) }()

	var req chargeRequest
	if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, 1<<20)).Decode(&req); err != nil {
		chargesTotal.WithLabelValues("bad_request").Inc()
		writeError(w, http.StatusBadRequest, "invalid JSON body")
		return
	}
	if err := validate(req, s.cfg); err != nil {
		chargesTotal.WithLabelValues("invalid").Inc()
		writeError(w, http.StatusUnprocessableEntity, err.Error())
		return
	}

	key := "pay:idem:" + req.OrderID
	if cached, ok := s.lookup(r.Context(), key); ok {
		var resp chargeResponse
		if err := json.Unmarshal([]byte(cached), &resp); err == nil {
			resp.Duplicate = true
			chargesTotal.WithLabelValues("duplicate").Inc()
			code := http.StatusOK
			if resp.Status != "SUCCEEDED" {
				code = http.StatusPaymentRequired
			}
			writeJSON(w, code, resp)
			return
		}
	}

	resp := s.decide(r, req)
	body, _ := json.Marshal(resp)
	s.remember(r.Context(), key, string(body))

	code := http.StatusOK
	if resp.Status != "SUCCEEDED" {
		code = http.StatusPaymentRequired
		chargesTotal.WithLabelValues("declined").Inc()
	} else {
		chargesTotal.WithLabelValues("succeeded").Inc()
	}
	writeJSON(w, code, resp)
}

func (s *server) decide(r *http.Request, req chargeRequest) chargeResponse {
	resp := chargeResponse{OrderID: req.OrderID, Amount: req.Amount, Currency: req.Currency}

	if r.Header.Get("X-Chaos") == "fail" {
		resp.Status, resp.Reason = "DECLINED", "chaos header"
		return resp
	}
	if s.cfg.failRate > 0 && mrand.Float64() < s.cfg.failRate {
		resp.Status, resp.Reason = "DECLINED", "simulated gateway failure"
		return resp
	}
	resp.Status = "SUCCEEDED"
	resp.TxID = "tx-" + randomHex(8)
	return resp
}

func validate(req chargeRequest, cfg config) error {
	if strings.TrimSpace(req.OrderID) == "" {
		return errors.New("orderId is required")
	}
	if req.Amount <= 0 || math.IsNaN(req.Amount) || math.IsInf(req.Amount, 0) {
		return errors.New("amount must be positive")
	}
	if req.Amount > cfg.maxAmount {
		return fmt.Errorf("amount %.2f exceeds limit %.2f", req.Amount, cfg.maxAmount)
	}
	if req.Currency == "" {
		return errors.New("currency is required")
	}
	if req.Currency != cfg.currency {
		return fmt.Errorf("unsupported currency %q, expected %q", req.Currency, cfg.currency)
	}
	return nil
}

// lookup / remember 封装 Redis 幂等，Redis 异常时退回进程内 map。
func (s *server) lookup(ctx context.Context, key string) (string, bool) {
	if s.redis != nil {
		val, err := s.redis.Get(ctx, key).Result()
		if err == nil {
			return val, true
		}
		if !errors.Is(err, redis.Nil) {
			redisUp.Set(0)
			s.log.Warn("redis get failed", "err", err)
		}
	}
	if v, ok := s.memory.Load(key); ok {
		return v.(string), true
	}
	return "", false
}

func (s *server) remember(ctx context.Context, key, val string) {
	if s.redis != nil {
		if err := s.redis.Set(ctx, key, val, 24*time.Hour).Err(); err == nil {
			redisUp.Set(1)
			return
		} else {
			redisUp.Set(0)
			s.log.Warn("redis set failed", "err", err)
		}
	}
	s.memory.Store(key, val)
}

func writeJSON(w http.ResponseWriter, code int, v any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(code)
	_ = json.NewEncoder(w).Encode(v)
}

func writeError(w http.ResponseWriter, code int, msg string) {
	writeJSON(w, code, map[string]string{"error": msg})
}

func randomHex(n int) string {
	b := make([]byte, n)
	_, _ = rand.Read(b)
	return hex.EncodeToString(b)
}

func envString(k, def string) string {
	if v, ok := os.LookupEnv(k); ok && v != "" {
		return v
	}
	return def
}

func envInt(k string, def int) int {
	if v, ok := os.LookupEnv(k); ok {
		if n, err := strconv.Atoi(v); err == nil {
			return n
		}
	}
	return def
}

func envFloat(k string, def float64) float64 {
	if v, ok := os.LookupEnv(k); ok {
		if f, err := strconv.ParseFloat(v, 64); err == nil {
			return f
		}
	}
	return def
}
