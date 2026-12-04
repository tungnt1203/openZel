//! Bảng đường dẫn của API.

use axum::{
    extract::DefaultBodyLimit,
    routing::{get, post, put},
    Router,
};
use sqlx::PgPool;

use crate::{auth, chat, devices, files, groups, posts, profile, social, App};

pub fn router(db: PgPool) -> Router {
    let app = App::new(db);
    Router::new()
        .route("/v1/register", post(auth::register))
        .route("/v1/login", post(auth::login))
        .route("/v1/logout", post(auth::logout))
        .route("/v1/users", get(social::find_user))
        .route("/v1/friends", get(social::list_friends))
        .route("/v1/friends/{user_id}", post(social::add_friend).delete(social::remove_friend))
        .route("/v1/groups", get(groups::list).post(groups::create))
        .route("/v1/groups/{id}", put(groups::rename))
        .route("/v1/groups/{id}/members", post(groups::add))
        .route("/v1/groups/{id}/members/{user_id}", axum::routing::delete(groups::remove))
        .route("/v1/groups/{id}/members/{user_id}/role", put(groups::set_role))
        .route("/v1/groups/{id}/settings", put(groups::settings))
        .route("/v1/groups/{id}/requests/{user_id}", post(groups::approve).delete(groups::reject))
        .route("/v1/join", post(groups::join))
        .route("/v1/blocks", get(social::list_blocks))
        .route("/v1/blocks/{user_id}", put(social::block).delete(social::unblock))
        .route("/v1/profile", put(profile::update))
        .route("/v1/profiles", post(profile::list))
        .route("/v1/users/{user_id}/avatar", get(profile::avatar))
        .route("/v1/users/{user_id}/cover", get(profile::cover))
        .route("/v1/privacy", put(profile::privacy))
        .route("/v1/password", put(auth::change_password))
        .route("/v1/posts/activity", get(posts::activity).put(posts::seen))
        .route("/v1/posts/{id}", get(posts::one).delete(posts::remove))
        .route("/v1/posts/{id}/images/{position}", get(posts::image))
        .route("/v1/posts/{id}/like", put(posts::like).delete(posts::unlike))
        .route("/v1/posts/{id}/comments", get(posts::comments).post(posts::comment))
        .route("/v1/posts/{id}/comments/{comment}", axum::routing::delete(posts::remove_comment))
        .layer(DefaultBodyLimit::max(8 * 1024))
        .route("/v1/posts", get(posts::list).post(posts::create).layer(DefaultBodyLimit::max(posts::MAX_BODY)))
        .route(
            "/v1/profile/avatar",
            put(profile::set_avatar)
                .delete(profile::remove_avatar)
                .layer(DefaultBodyLimit::max(profile::MAX_AVATAR)),
        )
        .route(
            "/v1/profile/cover",
            put(profile::set_cover)
                .delete(profile::remove_cover)
                .layer(DefaultBodyLimit::max(profile::MAX_COVER)),
        )
        .route(
            "/v1/groups/{id}/avatar",
            get(groups::avatar)
                .put(groups::set_avatar)
                .delete(groups::remove_avatar)
                .layer(DefaultBodyLimit::max(profile::MAX_AVATAR)),
        )
        .route("/v1/devices", get(devices::list))
        .route("/v1/devices/current", put(devices::register))
        .route("/v1/devices/{id}", axum::routing::delete(devices::remove))
        .route(
            "/v1/key-packages",
            get(devices::count).post(devices::upload).layer(DefaultBodyLimit::max(256 * 1024)),
        )
        .route("/v1/users/{user_id}/key-packages/claim", post(devices::claim))
        .route("/v1/conversations", get(chat::list))
        .route("/v1/conversations/{id}/accept", post(chat::accept))
        .route("/v1/conversations/{id}/group-info", get(chat::group_info))
        .route("/v1/conversations/{id}/messages", get(chat::history))
        .route("/v1/ws", get(chat::websocket))
        .route(
            "/v1/files",
            post(files::upload).layer(DefaultBodyLimit::max(files::MAX_FILE)),
        )
        .route("/v1/files/{id}", get(files::download))
        .with_state(app)
}
