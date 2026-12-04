package io.home.shop.order.dto;

import java.math.BigDecimal;

import com.fasterxml.jackson.annotation.JsonIgnoreProperties;

@JsonIgnoreProperties(ignoreUnknown = true)
public record PaymentResponse(
        String status,
        String orderId,
        String txId,
        BigDecimal amount,
        String currency,
        String reason) {
}
