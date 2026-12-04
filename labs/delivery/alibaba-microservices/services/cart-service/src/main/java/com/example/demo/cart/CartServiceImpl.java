package com.example.demo.cart;

import com.example.demo.api.CartItem;
import com.example.demo.api.CartService;
import org.apache.dubbo.config.annotation.DubboService;

import java.util.List;
import java.util.Map;
import java.util.concurrent.ConcurrentHashMap;

/**
 * 购物车用内存 Map 模拟，避免依赖 Redis 镜像。
 * 生产环境把这里换成 Redis / 数据库即可，接口不变。
 */
@DubboService
public class CartServiceImpl implements CartService {
    private final Map<String, Map<String, Integer>> carts = new ConcurrentHashMap<>();

    @Override
    public void addItem(String user, String productId, int quantity) {
        if (quantity <= 0) {
            throw new IllegalArgumentException("quantity must be positive");
        }
        carts.computeIfAbsent(user, ignored -> new ConcurrentHashMap<>())
                .merge(productId, quantity, Integer::sum);
    }

    @Override
    public List<CartItem> items(String user) {
        Map<String, Integer> cart = carts.getOrDefault(user, Map.of());
        return cart.entrySet().stream()
                .map(e -> new CartItem(e.getKey(), e.getValue()))
                .toList();
    }

    @Override
    public void clear(String user) {
        carts.remove(user);
    }
}
