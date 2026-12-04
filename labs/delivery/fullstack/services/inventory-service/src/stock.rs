use std::collections::HashMap;
use std::sync::Mutex;
use std::time::Duration;

use redis::AsyncCommands;

use crate::store::{Inventory, ReserveError, ReserveResult};

/// 库存后端：配置了 Redis 就用 Redis 原子扣减，多副本共享同一份库存；
/// 没配置时退回进程内库存，只适合单副本本地调试。
pub enum Stock {
    Memory(Mutex<Inventory>),
    Redis(RedisStock),
}

pub struct RedisStock {
    conn: redis::aio::MultiplexedConnection,
    threshold: i64,
}

const RESERVE_LUA: &str = r#"
local v = redis.call('GET', KEYS[1])
if not v then return {-1, 0} end
local n = tonumber(v)
local q = tonumber(ARGV[1])
if n < q then return {0, n} end
return {1, redis.call('DECRBY', KEYS[1], q)}
"#;

const RELEASE_LUA: &str = r#"
if redis.call('EXISTS', KEYS[1]) == 0 then return -1 end
return redis.call('INCRBY', KEYS[1], ARGV[1])
"#;

fn stock_key(sku: &str) -> String {
    format!("shop:stock:{sku}")
}

impl Stock {
    pub async fn new(
        redis_addr: Option<String>,
        initial: HashMap<String, i64>,
        threshold: i64,
    ) -> Result<Self, String> {
        let Some(addr) = redis_addr.filter(|a| !a.trim().is_empty()) else {
            tracing::warn!("REDIS_ADDR is empty; using in-memory stock (single replica only)");
            return Ok(Self::Memory(Mutex::new(Inventory::new(initial, threshold))));
        };

        let mut last = String::new();
        for attempt in 1..=30 {
            match RedisStock::connect(&addr, &initial, threshold).await {
                Ok(redis) => {
                    tracing::info!(addr = %addr, "stock backend: redis");
                    return Ok(Self::Redis(redis));
                }
                Err(err) => {
                    last = err;
                    tracing::warn!(attempt, error = %last, "redis not ready for stock, retrying");
                    tokio::time::sleep(Duration::from_secs(2)).await;
                }
            }
        }
        // 配了 Redis 却连不上时不要退回内存：多副本会各扣各的，直接让 Pod 重启等 Redis。
        Err(format!("redis unavailable after retries: {last}"))
    }

    pub async fn reserve(&self, sku: &str, qty: i64) -> Result<ReserveResult, ReserveError> {
        if qty <= 0 {
            return Err(ReserveError::InvalidQty);
        }
        match self {
            Self::Memory(inv) => inv
                .lock()
                .expect("inventory lock poisoned")
                .reserve(sku, qty),
            Self::Redis(redis) => redis.reserve(sku, qty).await,
        }
    }

    pub async fn release(&self, sku: &str, qty: i64) -> Result<i64, ReserveError> {
        if qty <= 0 {
            return Err(ReserveError::InvalidQty);
        }
        match self {
            Self::Memory(inv) => inv
                .lock()
                .expect("inventory lock poisoned")
                .release(sku, qty),
            Self::Redis(redis) => redis.release(sku, qty).await,
        }
    }

    pub async fn get(&self, sku: &str) -> Result<Option<i64>, ReserveError> {
        match self {
            Self::Memory(inv) => Ok(inv
                .lock()
                .expect("inventory lock poisoned")
                .get(sku)),
            Self::Redis(redis) => redis.get(sku).await,
        }
    }
}

impl RedisStock {
    async fn connect(
        addr: &str,
        initial: &HashMap<String, i64>,
        threshold: i64,
    ) -> Result<Self, String> {
        let client = redis::Client::open(format!("redis://{addr}"))
            .map_err(|e| format!("redis client: {e}"))?;
        let mut conn = client
            .get_multiplexed_async_connection()
            .await
            .map_err(|e| format!("redis connect: {e}"))?;

        for (sku, qty) in initial {
            let _: bool = conn
                .set_nx(stock_key(sku), *qty)
                .await
                .map_err(|e| format!("seed {sku}: {e}"))?;
        }
        Ok(Self { conn, threshold })
    }

    async fn reserve(&self, sku: &str, qty: i64) -> Result<ReserveResult, ReserveError> {
        let mut conn = self.conn.clone();
        let result: Vec<i64> = redis::Script::new(RESERVE_LUA)
            .key(stock_key(sku))
            .arg(qty)
            .invoke_async(&mut conn)
            .await
            .map_err(|e| ReserveError::Backend(e.to_string()))?;

        match result.as_slice() {
            [-1, _] => Err(ReserveError::UnknownSku),
            [0, remaining] => Err(ReserveError::Insufficient { remaining: *remaining }),
            [1, remaining] => Ok(ReserveResult {
                sku: sku.to_string(),
                remaining: *remaining,
                low_stock: *remaining <= self.threshold,
            }),
            _ => Err(ReserveError::Backend("unexpected redis script result".into())),
        }
    }

    async fn release(&self, sku: &str, qty: i64) -> Result<i64, ReserveError> {
        let mut conn = self.conn.clone();
        let remaining: i64 = redis::Script::new(RELEASE_LUA)
            .key(stock_key(sku))
            .arg(qty)
            .invoke_async(&mut conn)
            .await
            .map_err(|e| ReserveError::Backend(e.to_string()))?;
        if remaining < 0 {
            return Err(ReserveError::UnknownSku);
        }
        Ok(remaining)
    }

    async fn get(&self, sku: &str) -> Result<Option<i64>, ReserveError> {
        let mut conn = self.conn.clone();
        conn.get(stock_key(sku))
            .await
            .map_err(|e| ReserveError::Backend(e.to_string()))
    }
}
