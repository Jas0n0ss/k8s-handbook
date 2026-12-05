mod nacos;
mod otel;
mod stock;
mod store;

use axum::extract::{Path, Request, State};
use axum::http::{StatusCode, header};
use axum::middleware::{self, Next};
use axum::response::{IntoResponse, Response};
use axum::routing::{get, post};
use axum::{Json, Router};
use opentelemetry::global;
use opentelemetry::propagation::Extractor;
use opentelemetry_sdk::propagation::TraceContextPropagator;
use tracing::Instrument;
use tracing_opentelemetry::OpenTelemetrySpanExt;
use prometheus::{Encoder, Histogram, HistogramOpts, IntCounterVec, Opts, Registry, TextEncoder};
use serde::Serialize;
use serde_json::json;
use std::collections::HashMap;
use std::sync::Arc;
use std::time::{Duration, Instant};
use store::ReserveError;

#[derive(Clone, Serialize)]
struct Config {
    low_stock_threshold: i64,
    fail_rate: f64,
    sku_limit: i64,
}

struct Metrics {
    registry: Registry,
    reserve_total: IntCounterVec,
    latency: Histogram,
}

impl Metrics {
    fn new() -> Self {
        let registry = Registry::new();
        let reserve_total = IntCounterVec::new(
            Opts::new("inventory_reserve_total", "Reserve attempts by result."),
            &["result"],
        )
        .expect("counter");
        let latency = Histogram::with_opts(
            HistogramOpts::new(
                "inventory_reserve_duration_seconds",
                "Reserve handler latency.",
            )
            .buckets(vec![0.001, 0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5]),
        )
        .expect("histogram");
        registry.register(Box::new(reserve_total.clone())).expect("register counter");
        registry.register(Box::new(latency.clone())).expect("register histogram");
        Self {
            registry,
            reserve_total,
            latency,
        }
    }

    fn render(&self) -> String {
        let mut buf = Vec::new();
        let encoder = TextEncoder::new();
        let _ = encoder.encode(&self.registry.gather(), &mut buf);
        String::from_utf8(buf).unwrap_or_default()
    }
}

#[derive(Clone)]
struct AppState {
    stock: Arc<stock::Stock>,
    cfg: Arc<Config>,
    metrics: Arc<Metrics>,
}

#[tokio::main]
async fn main() {
    // 即使没有 exporter，也要设置 W3C 传播器；这样本地/E2E 仍能验证 traceparent。
    global::set_text_map_propagator(TraceContextPropagator::new());
    let provider = otel::init("inventory-service");

    let namespace = env("NACOS_NAMESPACE", "shop");
    let mut cfg = Config {
        low_stock_threshold: env_int("LOW_STOCK_THRESHOLD", 10),
        fail_rate: env_float("CHAOS_FAIL_RATE", 0.0),
        sku_limit: env_int("SKU_LIMIT", 5),
    };

    let nacos_base = env("NACOS_ADDR", "");
    if !nacos_base.is_empty() {
        match nacos::fetch_config(&nacos_base, &namespace, "inventory-service.properties").await {
            Ok(props) => {
                if let Some(v) = props.get("inventory.low_stock_threshold").and_then(|v| v.parse().ok()) {
                    cfg.low_stock_threshold = v;
                }
                if let Some(v) = props.get("inventory.chaos_fail_rate").and_then(|v| v.parse().ok()) {
                    cfg.fail_rate = v;
                }
                tracing::info!(threshold = cfg.low_stock_threshold, fail_rate = cfg.fail_rate, "nacos config applied");
            }
            Err(err) => tracing::warn!(error = %err, "nacos config unavailable, using env defaults"),
        }
    }

    let initial: HashMap<String, i64> = [
        ("SKU-001", 100),
        ("SKU-002", 50),
        ("SKU-003", 20),
    ]
    .iter()
    .map(|(k, v)| (k.to_string(), *v))
    .collect();

    let stock = stock::Stock::new(
        std::env::var("REDIS_ADDR").ok(),
        initial,
        cfg.low_stock_threshold,
    )
    .await
    .expect("stock backend unavailable");

    let state = AppState {
        stock: Arc::new(stock),
        cfg: Arc::new(cfg),
        metrics: Arc::new(Metrics::new()),
    };

    if !nacos_base.is_empty() {
        let reg = Arc::new(nacos::Nacos::new(
            nacos_base.clone(),
            namespace.clone(),
            "inventory-service",
            env("POD_IP", "127.0.0.1"),
            env_int("PORT", 8080) as u16,
        ));
        match reg.register().await {
            Ok(()) => {
                let hb = reg.clone();
                tokio::spawn(async move { hb.heartbeat_loop(Duration::from_secs(5)).await });
            }
            Err(err) => tracing::warn!(error = %err, "nacos registration failed"),
        }
    }

    let app = Router::new()
        .route("/reserve", post(reserve))
        .route("/release", post(release))
        .route("/stock/{sku}", get(get_stock))
        .route("/config", get(config))
        .route("/healthz", get(|| async { "ok" }))
        .route("/readyz", get(|| async { "ready" }))
        .route("/metrics", get(metrics))
        .with_state(state)
        .layer(middleware::from_fn(trace_http));

    let addr = format!("0.0.0.0:{}", env("PORT", "8080"));
    tracing::info!(%addr, "inventory-service listening");
    let listener = tokio::net::TcpListener::bind(&addr).await.expect("bind");
    axum::serve(listener, app)
        .with_graceful_shutdown(shutdown_signal())
        .await
        .expect("serve");

    if let Some(p) = provider {
        let _ = p.shutdown();
    }
}

#[derive(serde::Deserialize)]
struct ReserveRequest {
    sku: String,
    qty: i64,
}

struct HeaderExtractor<'a>(&'a axum::http::HeaderMap);

impl Extractor for HeaderExtractor<'_> {
    fn get(&self, key: &str) -> Option<&str> {
        self.0.get(key).and_then(|v| v.to_str().ok())
    }

    fn keys(&self) -> Vec<&str> {
        self.0.keys().map(|k| k.as_str()).collect()
    }
}

/// 从入站请求提取 traceparent，创建 server span，并把 handler future 包进该 span。
async fn trace_http(req: Request, next: Next) -> Response {
    let parent = global::get_text_map_propagator(|p| p.extract(&HeaderExtractor(req.headers())));
    let method = req.method().clone();
    let path = req.uri().path().to_owned();
    let span = tracing::info_span!(
        "http.server",
        http.method = %method,
        http.target = %path,
        http.status_code = tracing::field::Empty,
        otel.kind = "server",
    );
    let _ = span.set_parent(parent);
    let response = next.run(req).instrument(span.clone()).await;
    span.record("http.status_code", response.status().as_u16());
    response
}

async fn reserve(State(state): State<AppState>, Json(req): Json<ReserveRequest>) -> Response {
    let start = Instant::now();
    if state.cfg.fail_rate > 0.0 && rand::random_bool(state.cfg.fail_rate) {
        state.metrics.reserve_total.with_label_values(&["chaos"]).inc();
        return (
            StatusCode::INTERNAL_SERVER_ERROR,
            Json(json!({"error": "simulated inventory failure"})),
        )
            .into_response();
    }

    let result = state.stock.reserve(&req.sku, req.qty).await;
    state
        .metrics
        .latency
        .observe(start.elapsed().as_secs_f64());

    match result {
        Ok(r) => {
            state.metrics.reserve_total.with_label_values(&["ok"]).inc();
            tracing::info!(sku = %r.sku, remaining = r.remaining, "stock reserved");
            Json(json!({
                "reserved": true,
                "sku": r.sku,
                "qty": req.qty,
                "remaining": r.remaining,
                "lowStock": r.low_stock,
            }))
            .into_response()
        }
        Err(ReserveError::Insufficient { remaining }) => {
            state.metrics.reserve_total.with_label_values(&["insufficient"]).inc();
            (
                StatusCode::CONFLICT,
                Json(json!({"reserved": false, "error": "insufficient stock", "remaining": remaining})),
            )
                .into_response()
        }
        Err(ReserveError::UnknownSku) => {
            state.metrics.reserve_total.with_label_values(&["unknown"]).inc();
            (
                StatusCode::NOT_FOUND,
                Json(json!({"reserved": false, "error": "unknown sku"})),
            )
                .into_response()
        }
        Err(ReserveError::InvalidQty) => {
            state.metrics.reserve_total.with_label_values(&["invalid"]).inc();
            (
                StatusCode::UNPROCESSABLE_ENTITY,
                Json(json!({"reserved": false, "error": "qty must be positive"})),
            )
                .into_response()
        }
        Err(ReserveError::Backend(err)) => {
            state.metrics.reserve_total.with_label_values(&["backend"]).inc();
            tracing::error!(error = %err, "stock backend failed");
            (
                StatusCode::SERVICE_UNAVAILABLE,
                Json(json!({"reserved": false, "error": "stock backend unavailable"})),
            )
                .into_response()
        }
    }
}

async fn release(State(state): State<AppState>, Json(req): Json<ReserveRequest>) -> Response {
    let result = state.stock.release(&req.sku, req.qty).await;
    match result {
        Ok(remaining) => Json(json!({"released": true, "sku": req.sku, "remaining": remaining})).into_response(),
        Err(ReserveError::UnknownSku) => (
            StatusCode::NOT_FOUND,
            Json(json!({"released": false, "error": "unknown sku"})),
        )
            .into_response(),
        Err(ReserveError::Backend(err)) => {
            tracing::error!(error = %err, "stock backend failed");
            (
                StatusCode::SERVICE_UNAVAILABLE,
                Json(json!({"released": false, "error": "stock backend unavailable"})),
            )
                .into_response()
        }
        Err(_) => (
            StatusCode::UNPROCESSABLE_ENTITY,
            Json(json!({"released": false, "error": "qty must be positive"})),
        )
            .into_response(),
    }
}

async fn get_stock(State(state): State<AppState>, Path(sku): Path<String>) -> Response {
    match state.stock.get(&sku).await {
        Ok(Some(v)) => Json(json!({"sku": sku, "remaining": v})).into_response(),
        Ok(None) => (StatusCode::NOT_FOUND, Json(json!({"error": "unknown sku"}))).into_response(),
        Err(ReserveError::Backend(err)) => {
            tracing::error!(error = %err, "stock backend failed");
            (
                StatusCode::SERVICE_UNAVAILABLE,
                Json(json!({"error": "stock backend unavailable"})),
            )
                .into_response()
        }
        Err(_) => (StatusCode::INTERNAL_SERVER_ERROR, Json(json!({"error": "stock read failed"}))).into_response(),
    }
}

async fn config(State(state): State<AppState>) -> Json<Config> {
    Json((*state.cfg).clone())
}

async fn metrics(State(state): State<AppState>) -> Response {
    (
        [(header::CONTENT_TYPE, "text/plain; version=0.0.4")],
        state.metrics.render(),
    )
        .into_response()
}

async fn shutdown_signal() {
    let ctrl_c = async {
        tokio::signal::ctrl_c().await.expect("ctrl_c");
    };
    #[cfg(unix)]
    let terminate = async {
        tokio::signal::unix::signal(tokio::signal::unix::SignalKind::terminate())
            .expect("signal")
            .recv()
            .await;
    };
    #[cfg(not(unix))]
    let terminate = std::future::pending::<()>();
    tokio::select! {
        _ = ctrl_c => {},
        _ = terminate => {},
    }
}

fn env(key: &str, default: &str) -> String {
    std::env::var(key).unwrap_or_else(|_| default.to_string())
}

fn env_int(key: &str, default: i64) -> i64 {
    std::env::var(key)
        .ok()
        .and_then(|v| v.parse().ok())
        .unwrap_or(default)
}

fn env_float(key: &str, default: f64) -> f64 {
    std::env::var(key)
        .ok()
        .and_then(|v| v.parse().ok())
        .unwrap_or(default)
}
