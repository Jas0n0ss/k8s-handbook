package io.home.shop.order.service;

public class OrderNotFoundException extends RuntimeException {

    public OrderNotFoundException(String id) {
        super("order " + id + " not found");
    }
}
