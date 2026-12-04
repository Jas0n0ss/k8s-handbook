package com.example.demo.checkout;

import com.example.demo.api.CartItem;
import com.example.demo.api.CartService;
import com.example.demo.api.Product;
import org.apache.dubbo.config.annotation.DubboReference;
import org.springframework.cloud.client.loadbalancer.LoadBalanced;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;
import org.springframework.http.HttpStatus;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RequestParam;
import org.springframework.web.bind.annotation.RestController;
import org.springframework.web.client.RestClient;
import org.springframework.web.server.ResponseStatusException;

import java.time.Instant;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.UUID;
import java.util.concurrent.ConcurrentHashMap;

@RestController
@RequestMapping("/api")
public class CheckoutController {
    private final Map<String, Order> orders = new ConcurrentHashMap<>();
    private final RestClient productClient;
    @DubboReference
    private CartService cartService;

    public CheckoutController(RestClient.Builder loadBalancedBuilder) {
        this.productClient = loadBalancedBuilder.build();
    }

    @PostMapping("/checkout")
    public Order checkout(@RequestParam(defaultValue = "demo") String user) {
        List<CartItem> cart = cartService.items(user);
        if (cart.isEmpty()) {
            throw new ResponseStatusException(HttpStatus.BAD_REQUEST, "cart is empty");
        }
        List<OrderLine> lines = new ArrayList<>();
        long total = 0;
        for (CartItem item : cart) {
            Product product = productClient.get()
                    .uri("http://product-service/api/products/{id}", item.getProductId())
                    .retrieve()
                    .body(Product.class);
            if (product == null) {
                continue;
            }
            long subtotal = product.getPriceCents() * item.getQuantity();
            total += subtotal;
            lines.add(new OrderLine(product.getId(), product.getName(),
                    item.getQuantity(), product.getPriceCents(), subtotal));
        }
        cartService.clear(user);
        Order order = new Order("ORD-" + UUID.randomUUID().toString().substring(0, 8),
                user, total, lines, Instant.now());
        orders.put(order.id(), order);
        return order;
    }

    @GetMapping("/orders")
    public List<Order> orders() {
        return orders.values().stream()
                .sorted((a, b) -> b.createdAt().compareTo(a.createdAt()))
                .limit(20)
                .toList();
    }

    public record OrderLine(String productId, String name, int quantity, long priceCents, long subtotalCents) {
    }

    public record Order(String id, String user, long totalCents, List<OrderLine> lines, Instant createdAt) {
    }

    @Configuration
    static class HttpClientConfig {
        @Bean
        @LoadBalanced
        RestClient.Builder loadBalancedRestClientBuilder() {
            return RestClient.builder();
        }
    }
}
