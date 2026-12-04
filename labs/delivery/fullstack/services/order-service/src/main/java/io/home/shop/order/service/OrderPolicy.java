package io.home.shop.order.service;

import java.math.BigDecimal;
import java.util.regex.Pattern;

import io.home.shop.order.config.AppProperties;
import io.home.shop.order.dto.CreateOrderRequest;

/**
 * 纯函数校验，方便单测；业务规则可以由 Nacos 配置调整。
 */
public final class OrderPolicy {

    private static final Pattern SKU = Pattern.compile("^SKU-\\d{3}$");

    private OrderPolicy() {
    }

    public static void validate(CreateOrderRequest request, AppProperties properties) {
        if (request.sku() == null || !SKU.matcher(request.sku()).matches()) {
            throw new InvalidOrderException("sku must look like SKU-001");
        }
        if (request.qty() < 1) {
            throw new InvalidOrderException("qty must be at least 1");
        }
        if (request.qty() > properties.maxQty()) {
            throw new InvalidOrderException("qty exceeds limit " + properties.maxQty());
        }
        BigDecimal amount = request.amount();
        if (amount == null || amount.signum() <= 0) {
            throw new InvalidOrderException("amount must be positive");
        }
        if (amount.compareTo(properties.maxItemAmount()) > 0) {
            throw new InvalidOrderException("amount exceeds per-order limit " + properties.maxItemAmount());
        }
        if (amount.compareTo(properties.maxAmount()) > 0) {
            throw new InvalidOrderException("amount exceeds total limit " + properties.maxAmount());
        }
    }
}
