use std::net::SocketAddr;

#[tokio::main]
async fn main() -> Result<(), Box<dyn std::error::Error>> {
    let url = std::env::var("DATABASE_URL")?;
    // Chưa có TLS: mặc định chỉ nghe trên máy này.
    let addr = std::env::var("OPENZEL_ADDR").unwrap_or_else(|_| "127.0.0.1:8080".into());
    let db = sqlx::PgPool::connect(&url).await?;
    openzel_server::migrate(&db).await?;
    let listener = tokio::net::TcpListener::bind(&addr).await?;
    println!("openzel-server: http://{addr}");
    let app = openzel_server::router(db).into_make_service_with_connect_info::<SocketAddr>();
    axum::serve(listener, app).await?;
    Ok(())
}
