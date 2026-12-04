use std::collections::HashMap;
use std::sync::Mutex;

#[derive(Debug, PartialEq)]
pub struct ReserveResult {
    pub sku: String,
    pub remaining: i64,
    pub low_stock: bool,
}

#[derive(Debug, PartialEq)]
pub enum ReserveError {
    UnknownSku,
    InvalidQty,
    Insufficient { remaining: i64 },
    Backend(String),
}

pub struct Inventory {
    stock: Mutex<HashMap<String, i64>>,
    low_stock_threshold: i64,
}

impl Inventory {
    pub fn new(initial: HashMap<String, i64>, low_stock_threshold: i64) -> Self {
        Self {
            stock: Mutex::new(initial),
            low_stock_threshold,
        }
    }

    pub fn get(&self, sku: &str) -> Option<i64> {
        self.stock
            .lock()
            .expect("stock lock poisoned")
            .get(sku)
            .copied()
    }

    pub fn reserve(&self, sku: &str, qty: i64) -> Result<ReserveResult, ReserveError> {
        if qty <= 0 {
            return Err(ReserveError::InvalidQty);
        }
        let mut stock = self.stock.lock().expect("stock lock poisoned");
        let remaining = stock.get_mut(sku).ok_or(ReserveError::UnknownSku)?;
        if *remaining < qty {
            return Err(ReserveError::Insufficient {
                remaining: *remaining,
            });
        }
        *remaining -= qty;
        Ok(ReserveResult {
            sku: sku.to_string(),
            remaining: *remaining,
            low_stock: *remaining <= self.low_stock_threshold,
        })
    }

    /// 补偿动作：支付失败时把预占的库存还回去。
    pub fn release(&self, sku: &str, qty: i64) -> Result<i64, ReserveError> {
        if qty <= 0 {
            return Err(ReserveError::InvalidQty);
        }
        let mut stock = self.stock.lock().expect("stock lock poisoned");
        let remaining = stock.get_mut(sku).ok_or(ReserveError::UnknownSku)?;
        *remaining += qty;
        Ok(*remaining)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn inv() -> Inventory {
        let mut stock = HashMap::new();
        stock.insert("SKU-001".to_string(), 3);
        Inventory::new(stock, 2)
    }

    #[test]
    fn reserve_reduces_stock() {
        let i = inv();
        let r = i.reserve("SKU-001", 2).unwrap();
        assert_eq!(r.remaining, 1);
        assert!(r.low_stock);
        assert_eq!(i.get("SKU-001"), Some(1));
    }

    #[test]
    fn reserve_rejects_overflow() {
        let i = inv();
        assert_eq!(
            i.reserve("SKU-001", 4),
            Err(ReserveError::Insufficient { remaining: 3 })
        );
        assert_eq!(i.get("SKU-001"), Some(3));
    }

    #[test]
    fn release_compensates() {
        let i = inv();
        i.reserve("SKU-001", 2).unwrap();
        assert_eq!(i.release("SKU-001", 2).unwrap(), 3);
    }

    #[test]
    fn unknown_and_invalid() {
        let i = inv();
        assert_eq!(i.reserve("SKU-404", 1), Err(ReserveError::UnknownSku));
        assert_eq!(i.reserve("SKU-001", 0), Err(ReserveError::InvalidQty));
    }
}
