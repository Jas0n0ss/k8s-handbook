package io.home.shop.order.web;

import java.time.Instant;
import java.util.LinkedHashMap;
import java.util.Map;

import org.springframework.http.HttpStatus;
import org.springframework.http.ResponseEntity;
import org.springframework.web.bind.MethodArgumentNotValidException;
import org.springframework.web.bind.annotation.ExceptionHandler;
import org.springframework.web.bind.annotation.RestControllerAdvice;

import io.home.shop.order.client.DependencyException;
import io.home.shop.order.client.InsufficientStockException;
import io.home.shop.order.client.PaymentDeclinedException;
import io.home.shop.order.service.InvalidOrderException;
import io.home.shop.order.service.OrderNotFoundException;

@RestControllerAdvice
public class GlobalExceptionHandler {

    @ExceptionHandler(InvalidOrderException.class)
    public ResponseEntity<Map<String, Object>> invalid(InvalidOrderException e) {
        return body(HttpStatus.UNPROCESSABLE_ENTITY, e.getMessage(), null);
    }

    @ExceptionHandler(MethodArgumentNotValidException.class)
    public ResponseEntity<Map<String, Object>> validation(MethodArgumentNotValidException e) {
        String message = e.getBindingResult().getFieldErrors().stream()
                .findFirst()
                .map(err -> err.getField() + ": " + err.getDefaultMessage())
                .orElse("invalid request");
        return body(HttpStatus.BAD_REQUEST, message, null);
    }

    @ExceptionHandler(InsufficientStockException.class)
    public ResponseEntity<Map<String, Object>> stock(InsufficientStockException e) {
        return body(HttpStatus.CONFLICT, e.getMessage(), Map.of("remaining", e.getRemaining()));
    }

    @ExceptionHandler(PaymentDeclinedException.class)
    public ResponseEntity<Map<String, Object>> declined(PaymentDeclinedException e) {
        return body(HttpStatus.PAYMENT_REQUIRED, "payment declined", Map.of("reason", e.getReason()));
    }

    @ExceptionHandler(OrderNotFoundException.class)
    public ResponseEntity<Map<String, Object>> missing(OrderNotFoundException e) {
        return body(HttpStatus.NOT_FOUND, e.getMessage(), null);
    }

    @ExceptionHandler(DependencyException.class)
    public ResponseEntity<Map<String, Object>> dependency(DependencyException e) {
        return body(HttpStatus.BAD_GATEWAY, e.getMessage(), null);
    }

    private ResponseEntity<Map<String, Object>> body(HttpStatus status, String message, Map<String, Object> extra) {
        Map<String, Object> payload = new LinkedHashMap<>();
        payload.put("timestamp", Instant.now().toString());
        payload.put("status", status.value());
        payload.put("error", message);
        if (extra != null) {
            payload.putAll(extra);
        }
        return ResponseEntity.status(status).body(payload);
    }
}
