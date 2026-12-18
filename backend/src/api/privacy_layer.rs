//! Middleware de trazas HTTP con privacidad por diseño (`PrivacyTraceLayer`, RF-16).
//!
//! Genera o propaga un `request_id` en formato UUID v4 y registra vía `tracing::info!`
//! únicamente metadatos seguros: `request_id`, `method`, `path` normalizado (sin query string
//! ni cuerpo), `status` y `latency_ms`. Jamás registra cuerpos JSON, coordenadas `lat`/`lng`,
//! `device_id` crudos ni cabeceras sensibles.

use std::future::Future;
use std::pin::Pin;
use std::task::{Context, Poll};
use std::time::Instant;

use axum::extract::MatchedPath;
use axum::http::header::HeaderName;
use axum::http::{HeaderValue, Request, Response};
use tower::{Layer, Service};
use uuid::Uuid;

/// Cabecera HTTP estándar para correlación de solicitudes.
pub const REQUEST_ID_HEADER: &str = "x-request-id";

/// Capa `tower::Layer` que envuelve servicios HTTP registrando trazas sanitizadas (RF-16).
#[derive(Debug, Clone, Copy, Default)]
pub struct PrivacyTraceLayer;

impl PrivacyTraceLayer {
    /// Construye una nueva instancia de [`PrivacyTraceLayer`].
    pub const fn new() -> Self {
        Self
    }
}

impl<S> Layer<S> for PrivacyTraceLayer {
    type Service = PrivacyTraceService<S>;

    fn layer(&self, inner: S) -> Self::Service {
        PrivacyTraceService { inner }
    }
}

/// Servicio envolvente producido por [`PrivacyTraceLayer`].
#[derive(Debug, Clone)]
pub struct PrivacyTraceService<S> {
    inner: S,
}

impl<S, ReqBody, ResBody> Service<Request<ReqBody>> for PrivacyTraceService<S>
where
    S: Service<Request<ReqBody>, Response = Response<ResBody>> + Clone + Send + 'static,
    S::Future: Send + 'static,
    ReqBody: Send + 'static,
    ResBody: Send + 'static,
{
    type Response = S::Response;
    type Error = S::Error;
    type Future = Pin<Box<dyn Future<Output = Result<Self::Response, Self::Error>> + Send>>;

    fn poll_ready(&mut self, cx: &mut Context<'_>) -> Poll<Result<(), Self::Error>> {
        self.inner.poll_ready(cx)
    }

    fn call(&mut self, req: Request<ReqBody>) -> Self::Future {
        let request_id = extract_or_generate_request_id(&req);
        let method = req.method().clone();
        // Usa MatchedPath si el router ya resolvió la ruta, o exclusivamente uri.path() sin query string.
        let path = req
            .extensions()
            .get::<MatchedPath>()
            .map(|matched| matched.as_str().to_owned())
            .unwrap_or_else(|| req.uri().path().to_owned());

        let started_at = Instant::now();
        let fut = self.inner.call(req);

        Box::pin(async move {
            let mut response = fut.await?;
            let status = response.status().as_u16();
            let latency_ms = started_at.elapsed().as_millis();

            if let Ok(header_value) = HeaderValue::from_str(&request_id) {
                response
                    .headers_mut()
                    .insert(HeaderName::from_static(REQUEST_ID_HEADER), header_value);
            }

            tracing::info!(
                target: "bumpoelec::http",
                request_id = %request_id,
                method = %method,
                path = %path,
                status,
                latency_ms = %latency_ms,
                "http request completed"
            );

            Ok(response)
        })
    }
}

/// Acepta `x-request-id` entrante solo si es un UUID válido; en caso contrario genera un UUID v4 nuevo.
///
/// Restringir a UUID válidos evita que valores arbitrarios o sensibles enviados en cabeceras
/// terminen escritos en los logs estructurados.
fn extract_or_generate_request_id<B>(req: &Request<B>) -> String {
    req.headers()
        .get(REQUEST_ID_HEADER)
        .and_then(|value| value.to_str().ok())
        .and_then(|raw| Uuid::parse_str(raw.trim()).ok())
        .unwrap_or_else(Uuid::new_v4)
        .to_string()
}

#[cfg(test)]
mod tests {
    use std::io;
    use std::sync::{Arc, Mutex};

    use axum::body::Body;
    use axum::http::{Method, StatusCode};
    use axum::routing::post;
    use axum::Router;
    use tower::ServiceExt;
    use tracing::instrument::WithSubscriber;
    use tracing_subscriber::fmt::MakeWriter;

    use super::*;

    #[derive(Clone, Default)]
    struct SharedLogBuffer {
        bytes: Arc<Mutex<Vec<u8>>>,
    }

    impl SharedLogBuffer {
        fn contents(&self) -> String {
            let guard = self
                .bytes
                .lock()
                .unwrap_or_else(std::sync::PoisonError::into_inner);
            String::from_utf8_lossy(&guard).into_owned()
        }
    }

    struct BufferWriter {
        bytes: Arc<Mutex<Vec<u8>>>,
    }

    impl io::Write for BufferWriter {
        fn write(&mut self, buf: &[u8]) -> io::Result<usize> {
            let mut guard = self
                .bytes
                .lock()
                .unwrap_or_else(std::sync::PoisonError::into_inner);
            guard.extend_from_slice(buf);
            Ok(buf.len())
        }

        fn flush(&mut self) -> io::Result<()> {
            Ok(())
        }
    }

    impl<'a> MakeWriter<'a> for SharedLogBuffer {
        type Writer = BufferWriter;

        fn make_writer(&'a self) -> Self::Writer {
            BufferWriter {
                bytes: Arc::clone(&self.bytes),
            }
        }
    }

    #[tokio::test]
    async fn logs_only_sanitized_metadata_and_strips_query_body_and_sensitive_headers() {
        let log_buffer = SharedLogBuffer::default();
        let subscriber = tracing_subscriber::fmt()
            .with_ansi(false)
            .with_max_level(tracing::Level::INFO)
            .with_writer(log_buffer.clone())
            .finish();

        let app = Router::new()
            .route("/api/v1/test-echo", post(|| async { StatusCode::OK }))
            .layer(PrivacyTraceLayer::new());

        let valid_uuid = Uuid::new_v4().to_string();
        let req = Request::builder()
            .method(Method::POST)
            .uri("/api/v1/test-echo?lat=10.4951234&lng=-66.8459876&device_id=secret-query-dev")
            .header(REQUEST_ID_HEADER, &valid_uuid)
            .header("authorization", "Bearer super-secret-token")
            .body(Body::from(
                r#"{"device_id":"secret-body-device-001","lat":10.4951234,"lng":-66.8459876}"#,
            ))
            .expect("valid request");

        let response = app
            .oneshot(req)
            .with_subscriber(subscriber)
            .await
            .expect("router should respond");

        assert_eq!(response.status(), StatusCode::OK);
        assert_eq!(
            response
                .headers()
                .get(REQUEST_ID_HEADER)
                .and_then(|v| v.to_str().ok()),
            Some(valid_uuid.as_str())
        );

        let logs = log_buffer.contents();
        assert!(
            logs.contains(&valid_uuid),
            "missing request_id in logs: {logs}"
        );
        assert!(logs.contains("POST"), "missing method in logs: {logs}");
        assert!(
            logs.contains("/api/v1/test-echo"),
            "missing path in logs: {logs}"
        );
        assert!(logs.contains("200"), "missing status in logs: {logs}");
        assert!(
            logs.contains("latency_ms="),
            "missing latency_ms in logs: {logs}"
        );

        // Auditoría estricta: cero query string, body ni cabeceras sensibles.
        for forbidden in [
            "10.4951234",
            "-66.8459876",
            "secret-query-dev",
            "secret-body-device-001",
            "super-secret-token",
            "?lat=",
        ] {
            assert!(
                !logs.contains(forbidden),
                "sensitive value '{forbidden}' leaked into logs: {logs}"
            );
        }
    }

    #[tokio::test]
    async fn replaces_non_uuid_request_id_to_prevent_pii_injection() {
        let log_buffer = SharedLogBuffer::default();
        let subscriber = tracing_subscriber::fmt()
            .with_ansi(false)
            .with_max_level(tracing::Level::INFO)
            .with_writer(log_buffer.clone())
            .finish();

        let app = Router::new()
            .route("/health", post(|| async { StatusCode::OK }))
            .layer(PrivacyTraceLayer::new());

        let req = Request::builder()
            .method(Method::POST)
            .uri("/health")
            .header(REQUEST_ID_HEADER, "injected-device-secret-999")
            .body(Body::empty())
            .expect("valid request");

        let response = app
            .oneshot(req)
            .with_subscriber(subscriber)
            .await
            .expect("router should respond");

        let returned_id = response
            .headers()
            .get(REQUEST_ID_HEADER)
            .and_then(|v| v.to_str().ok())
            .expect("x-request-id header must be present");
        assert!(Uuid::parse_str(returned_id).is_ok());

        let logs = log_buffer.contents();
        assert!(!logs.contains("injected-device-secret-999"));
        assert!(logs.contains(returned_id));
    }
}
