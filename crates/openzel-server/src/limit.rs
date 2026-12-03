//! Giới hạn tần suất trong bộ nhớ. Đủ cho một server, mất khi khởi động lại.

use std::{
    collections::HashMap,
    sync::Mutex,
    time::{Duration, Instant},
};

pub struct Limiter {
    max: usize,
    window: Duration,
    hits: Mutex<HashMap<String, Vec<Instant>>>,
}

impl Limiter {
    pub fn new(max: usize, window: Duration) -> Self {
        Limiter { max, window, hits: Mutex::new(HashMap::new()) }
    }

    /// Chiếm một lượt. Trả `false` nếu đã hết lượt.
    pub fn take(&self, key: &str) -> bool {
        let now = Instant::now();
        let mut hits = self.hits.lock().unwrap_or_else(|e| e.into_inner());
        hits.retain(|_, times| {
            times.retain(|t| now.duration_since(*t) < self.window);
            !times.is_empty()
        });
        let times = hits.entry(key.to_string()).or_default();
        if times.len() >= self.max {
            return false;
        }
        times.push(now);
        true
    }

    /// Trả lại lượt vừa chiếm (ví dụ đăng nhập đúng).
    pub fn refund(&self, key: &str) {
        let mut hits = self.hits.lock().unwrap_or_else(|e| e.into_inner());
        if let Some(times) = hits.get_mut(key) {
            times.pop();
        }
    }
}
