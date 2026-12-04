package io.home.shop.order.service;

import static org.junit.jupiter.api.Assertions.assertDoesNotThrow;
import static org.junit.jupiter.api.Assertions.assertThrows;

import java.math.BigDecimal;

import org.junit.jupiter.api.Test;

import io.home.shop.order.config.AppProperties;
import io.home.shop.order.dto.CreateOrderRequest;

class OrderPolicyTest {

    private final AppProperties props = new AppProperties(
            "http://inventory:8080", "http://payment:8080", "CNY",
            new BigDecimal("100000"), new BigDecimal("50000"), 5);

    @Test
    void acceptsValidOrder() {
        assertDoesNotThrow(() -> OrderPolicy.validate(
                new CreateOrderRequest("SKU-001", 2, new BigDecimal("299.00")), props));
    }

    @Test
    void rejectsBadSku() {
        assertThrows(InvalidOrderException.class, () -> OrderPolicy.validate(
                new CreateOrderRequest("sku-1", 1, BigDecimal.TEN), props));
    }

    @Test
    void rejectsQtyOverLimit() {
        assertThrows(InvalidOrderException.class, () -> OrderPolicy.validate(
                new CreateOrderRequest("SKU-001", 6, BigDecimal.TEN), props));
    }

    @Test
    void rejectsAmountOverLimit() {
        assertThrows(InvalidOrderException.class, () -> OrderPolicy.validate(
                new CreateOrderRequest("SKU-001", 1, new BigDecimal("50001")), props));
    }

    @Test
    void rejectsNegativeAmount() {
        assertThrows(InvalidOrderException.class, () -> OrderPolicy.validate(
                new CreateOrderRequest("SKU-001", 1, new BigDecimal("-1")), props));
    }
}
