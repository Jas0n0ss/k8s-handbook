package io.home.shop.order.dto;

import java.math.BigDecimal;

import jakarta.validation.constraints.DecimalMin;
import jakarta.validation.constraints.Min;
import jakarta.validation.constraints.NotBlank;

public record CreateOrderRequest(
        @NotBlank(message = "sku is required") String sku,
        @Min(value = 1, message = "qty must be at least 1") int qty,
        @DecimalMin(value = "0.01", message = "amount must be positive") BigDecimal amount) {
}
