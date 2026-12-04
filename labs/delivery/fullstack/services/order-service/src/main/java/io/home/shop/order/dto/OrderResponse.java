package io.home.shop.order.dto;

import java.math.BigDecimal;
import java.time.LocalDateTime;

import io.home.shop.order.domain.Order;

public record OrderResponse(
        String id,
        String sku,
        int qty,
        BigDecimal amount,
        String currency,
        String status,
        String paymentTxId,
        String idempotencyKey,
        String reason,
        LocalDateTime createdAt) {

    public static OrderResponse from(Order order) {
        return new OrderResponse(
                order.getId(),
                order.getSku(),
                order.getQty(),
                order.getAmount(),
                order.getCurrency(),
                order.getStatus().name(),
                order.getPaymentTxId(),
                order.getIdempotencyKey(),
                order.getReason(),
                order.getCreatedAt());
    }
}
