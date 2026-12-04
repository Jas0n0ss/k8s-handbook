package io.home.shop.order.config;

import java.math.BigDecimal;

import org.springframework.boot.context.properties.ConfigurationProperties;

/**
 * 业务参数全部可以由 Nacos 的 order-service.yaml 覆盖，改配置不用重新构建镜像。
 */
@ConfigurationProperties(prefix = "shop")
public record AppProperties(
        String inventoryUrl,
        String paymentUrl,
        String currency,
        BigDecimal maxAmount,
        BigDecimal maxItemAmount,
        int maxQty) {

    public AppProperties {
        inventoryUrl = defaultIfBlank(inventoryUrl, "http://inventory-service:8080");
        paymentUrl = defaultIfBlank(paymentUrl, "http://payment-service:8080");
        currency = defaultIfBlank(currency, "CNY");
        maxAmount = maxAmount == null ? new BigDecimal("100000") : maxAmount;
        maxItemAmount = maxItemAmount == null ? new BigDecimal("50000") : maxItemAmount;
        maxQty = maxQty <= 0 ? 5 : maxQty;
    }

    private static String defaultIfBlank(String value, String fallback) {
        return value == null || value.isBlank() ? fallback : value;
    }
}
