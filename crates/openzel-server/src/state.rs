//! Trạng thái dùng chung của mọi yêu cầu, và các hạn mức.

use std::{sync::Arc, time::Duration};

use sqlx::PgPool;

use crate::{auth, hub, limit::Limiter};

#[derive(Clone)]
pub(crate) struct App {
    pub(crate) db: PgPool,
    pub(crate) login_failures: Arc<Limiter>,
    pub(crate) registrations: Arc<Limiter>,
    pub(crate) searches: Arc<Limiter>,
    pub(crate) claims: Arc<Limiter>,
    pub(crate) sends: Arc<Limiter>,
    /// "Đã xem" và "đang gõ" có hạn mức riêng, không ăn vào hạn mức gửi tin.
    pub(crate) receipts: Arc<Limiter>,
    pub(crate) typing: Arc<Limiter>,
    pub(crate) uploads: Arc<Limiter>,
    /// Thư mục lưu file đã mã hoá.
    pub(crate) files: Arc<std::path::Path>,
    pub(crate) new_strangers: Arc<Limiter>,
    pub(crate) invites: Arc<Limiter>,
    pub(crate) new_groups: Arc<Limiter>,
    pub(crate) joins: Arc<Limiter>,
    pub(crate) avatar_uploads: Arc<Limiter>,
    pub(crate) posts: Arc<Limiter>,
    pub(crate) comments: Arc<Limiter>,
    pub(crate) hub: Arc<hub::Hub>,
    /// Dùng khi số không tồn tại, để thời gian trả lời không lộ điều đó.
    pub(crate) dummy_hash: Arc<str>,
}

impl App {
    pub(crate) fn new(db: PgPool) -> Self {
        App {
            db,
            login_failures: Arc::new(Limiter::new(5, Duration::from_secs(15 * 60))),
            registrations: Arc::new(Limiter::new(10, Duration::from_secs(60 * 60))),
            searches: Arc::new(Limiter::new(30, Duration::from_secs(60 * 60))),
            claims: Arc::new(Limiter::new(120, Duration::from_secs(60 * 60))),
            sends: Arc::new(Limiter::new(60, Duration::from_secs(60))),
            receipts: Arc::new(Limiter::new(60, Duration::from_secs(60))),
            typing: Arc::new(Limiter::new(30, Duration::from_secs(60))),
            uploads: Arc::new(Limiter::new(60, Duration::from_secs(60 * 60))),
            files: std::path::PathBuf::from(
                std::env::var("OPENZEL_FILES_DIR").unwrap_or_else(|_| "data/files".into()),
            )
            .into(),
            new_strangers: Arc::new(Limiter::new(20, Duration::from_secs(24 * 60 * 60))),
            invites: Arc::new(Limiter::new(20, Duration::from_secs(24 * 60 * 60))),
            new_groups: Arc::new(Limiter::new(10, Duration::from_secs(24 * 60 * 60))),
            joins: Arc::new(Limiter::new(30, Duration::from_secs(60 * 60))),
            avatar_uploads: Arc::new(Limiter::new(20, Duration::from_secs(60 * 60))),
            posts: Arc::new(Limiter::new(20, Duration::from_secs(60 * 60))),
            comments: Arc::new(Limiter::new(60, Duration::from_secs(60 * 60))),
            hub: Arc::default(),
            dummy_hash: auth::hash_blocking("khong-phai-mat-khau-that").expect("argon2").into(),
        }
    }
}
