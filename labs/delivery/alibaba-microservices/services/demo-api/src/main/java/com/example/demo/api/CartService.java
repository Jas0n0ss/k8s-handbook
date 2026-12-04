package com.example.demo.api;

import java.util.List;

/**
 * 前端和结算服务共用 Dubbo 接口。
 * 生产者：cart-service；消费者：frontend、checkout-service。
 */
public interface CartService {
    void addItem(String user, String productId, int quantity);

    List<CartItem> items(String user);

    void clear(String user);
}
