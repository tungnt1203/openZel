//! Các kết nối WebSocket đang mở, trong bộ nhớ của một server.

use std::{
    collections::HashMap,
    sync::{
        atomic::{AtomicU64, Ordering},
        Mutex,
    },
};

use tokio::sync::mpsc;
use uuid::Uuid;

struct Connection {
    id: u64,
    session: Vec<u8>,
    tx: mpsc::Sender<String>,
}

#[derive(Default)]
pub struct Hub {
    next: AtomicU64,
    users: Mutex<HashMap<Uuid, Vec<Connection>>>,
}

impl Hub {
    fn users(&self) -> std::sync::MutexGuard<'_, HashMap<Uuid, Vec<Connection>>> {
        self.users.lock().unwrap_or_else(|e| e.into_inner())
    }

    /// Bỏ `Connection` khỏi hub sẽ đóng kênh, và kết nối tự đóng theo.
    pub fn connect(&self, user: Uuid, session: Vec<u8>) -> (u64, mpsc::Receiver<String>) {
        let (tx, rx) = mpsc::channel(256);
        let id = self.next.fetch_add(1, Ordering::Relaxed);
        self.users().entry(user).or_default().push(Connection { id, session, tx });
        (id, rx)
    }

    fn retain(&self, user: Uuid, keep: impl FnMut(&Connection) -> bool) {
        let mut users = self.users();
        if let Some(list) = users.get_mut(&user) {
            list.retain(keep);
            if list.is_empty() {
                users.remove(&user);
            }
        }
    }

    pub fn online(&self, user: Uuid) -> bool {
        self.users().contains_key(&user)
    }

    pub fn disconnect(&self, user: Uuid, id: u64) {
        self.retain(user, |c| c.id != id);
    }

    pub fn disconnect_session(&self, user: Uuid, session: &[u8]) {
        self.retain(user, |c| c.session != session);
    }

    /// Kết nối đọc quá chậm bị đóng; client kết nối lại rồi đồng bộ.
    pub fn push(&self, user: Uuid, frame: &str, except_session: &[u8]) {
        self.retain(user, |c| c.session == except_session || c.tx.try_send(frame.to_string()).is_ok());
    }
}
