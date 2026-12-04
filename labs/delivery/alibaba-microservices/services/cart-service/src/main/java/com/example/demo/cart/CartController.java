package com.example.demo.cart;

import com.example.demo.api.CartItem;
import com.example.demo.api.CartService;
import org.springframework.web.bind.annotation.DeleteMapping;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.PathVariable;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RequestParam;
import org.springframework.web.bind.annotation.RestController;

import java.util.List;

/**
 * 调试入口：不经过 Dubbo，方便用 curl 直接验证 cart-service 本身是否正常。
 */
@RestController
@RequestMapping("/api/cart")
public class CartController {
    private final CartService cartService;

    public CartController(CartService cartService) {
        this.cartService = cartService;
    }

    @GetMapping("/{user}")
    public List<CartItem> items(@PathVariable String user) {
        return cartService.items(user);
    }

    @PostMapping("/{user}/items")
    public List<CartItem> add(@PathVariable String user,
                              @RequestParam String productId,
                              @RequestParam(defaultValue = "1") int quantity) {
        cartService.addItem(user, productId, quantity);
        return cartService.items(user);
    }

    @DeleteMapping("/{user}")
    public void clear(@PathVariable String user) {
        cartService.clear(user);
    }
}
