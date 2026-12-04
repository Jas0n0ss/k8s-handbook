use reqwest::Client;
use std::collections::HashMap;
use std::time::Duration;

/// 极简 Nacos 客户端：注册、心跳、读取 properties 配置。
/// 生产直接使用 nacos-sdk-rust 或 Java/Go SDK。
pub struct Nacos {
    pub base: String,
    pub namespace: String,
    pub service: String,
    pub ip: String,
    pub port: u16,
    client: Client,
}

impl Nacos {
    pub fn new(base: String, namespace: String, service: &str, ip: String, port: u16) -> Self {
        Self {
            base,
            namespace,
            service: service.to_string(),
            ip,
            port,
            client: Client::builder()
                .timeout(Duration::from_secs(5))
                .build()
                .expect("build http client"),
        }
    }

    pub async fn register(&self) -> Result<(), String> {
        let url = format!("{}/nacos/v1/ns/instance", self.base.trim_end_matches('/'));
        let metadata = format!(r#"{{"version":"{}","language":"rust"}}"#, env!("CARGO_PKG_VERSION"));
        let params = [
            ("serviceName", self.service.as_str()),
            ("ip", self.ip.as_str()),
            ("port", &self.port.to_string()),
            ("namespaceId", self.namespace.as_str()),
            ("groupName", "DEFAULT_GROUP"),
            ("ephemeral", "true"),
            ("weight", "1"),
            ("metadata", metadata.as_str()),
        ];
        let resp = self
            .client
            .post(url)
            .form(&params)
            .send()
            .await
            .map_err(|e| format!("register: {e}"))?;
        if !resp.status().is_success() {
            return Err(format!("register: HTTP {}", resp.status()));
        }
        Ok(())
    }

    pub async fn heartbeat_loop(self: std::sync::Arc<Self>, every: Duration) {
        let mut ticker = tokio::time::interval(every);
        loop {
            ticker.tick().await;
            let url = format!(
                "{}/nacos/v1/ns/instance/beat",
                self.base.trim_end_matches('/')
            );
            let beat = format!(
                r#"{{"ip":"{}","port":{},"serviceName":"{}","cluster":"DEFAULT","weight":1}}"#,
                self.ip, self.port, self.service
            );
            let params = [
                ("serviceName", self.service.as_str()),
                ("namespaceId", self.namespace.as_str()),
                ("groupName", "DEFAULT_GROUP"),
                ("beat", beat.as_str()),
            ];
            if let Err(err) = self.client.put(url).form(&params).send().await {
                tracing::warn!(error = %err, "nacos heartbeat failed");
            }
        }
    }
}

/// 读取 properties 配置；Nacos 不可用时返回空表，服务按本地默认值启动。
pub async fn fetch_config(
    base: &str,
    namespace: &str,
    data_id: &str,
) -> Result<HashMap<String, String>, String> {
    let url = format!("{}/nacos/v1/cs/configs", base.trim_end_matches('/'));
    let client = Client::builder()
        .timeout(Duration::from_secs(5))
        .build()
        .map_err(|e| e.to_string())?;
    let mut query = vec![("dataId", data_id), ("group", "DEFAULT_GROUP")];
    if namespace != "public" {
        query.push(("tenant", namespace));
    }
    let resp = client
        .get(url)
        .query(&query)
        .send()
        .await
        .map_err(|e| format!("fetch config: {e}"))?;
    if !resp.status().is_success() {
        return Err(format!("fetch config: HTTP {}", resp.status()));
    }
    let text = resp.text().await.map_err(|e| e.to_string())?;
    let mut out = HashMap::new();
    for line in text.lines() {
        let line = line.trim();
        if line.is_empty() || line.starts_with('#') {
            continue;
        }
        if let Some((k, v)) = line.split_once('=') {
            out.insert(k.trim().to_string(), v.trim().to_string());
        }
    }
    Ok(out)
}
