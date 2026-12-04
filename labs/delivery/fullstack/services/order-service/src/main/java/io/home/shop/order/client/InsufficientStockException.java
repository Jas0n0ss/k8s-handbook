package io.home.shop.order.client;

public class InsufficientStockException extends RuntimeException {

    private final int remaining;

    public InsufficientStockException(String message, int remaining) {
        super(message);
        this.remaining = remaining;
    }

    public int getRemaining() {
        return remaining;
    }
}
