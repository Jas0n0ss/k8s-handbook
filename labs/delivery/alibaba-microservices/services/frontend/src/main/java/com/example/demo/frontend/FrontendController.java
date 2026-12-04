package com.example.demo.frontend;

import com.example.demo.api.CartItem;
import com.example.demo.api.CartService;
import com.example.demo.api.Product;
import org.apache.dubbo.config.annotation.DubboReference;
import org.springframework.cloud.client.loadbalancer.LoadBalanced;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;
import org.springframework.core.ParameterizedTypeReference;
import org.springframework.stereotype.Controller;
import org.springframework.ui.Model;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.RequestParam;
import org.springframework.web.client.RestClient;

import java.util.List;
import java.util.Map;
import java.util.function.Function;
import java.util.stream.Collectors;

@Controller
public class FrontendController {
    private static final String USER = "demo";

    private final RestClient productClient;
    private final RestClient checkoutClient;

    @DubboReference
    private CartService cartService;

    public FrontendController(RestClient.Builder loadBalancedBuilder) {
        this.productClient = loadBalancedBuilder.build();
        this.checkoutClient = loadBalancedBuilder.build();
    }

    @GetMapping("/")
    public String index(Model model) {
        try {
            List<Product> products = productClient.get()
                    .uri("http://product-service/api/products")
                    .retrieve()
                    .body(new ParameterizedTypeReference<>() {
                    });
            model.addAttribute("products", products);
            model.addAttribute("banner", banner());
            model.addAttribute("cartLines", cartLines(products));
            model.addAttribute("totalCents", totalCents(products));
        } catch (Exception e) {
            model.addAttribute("error", "服务暂时不可用：" + e.getMessage());
            model.addAttribute("products", List.of());
            model.addAttribute("cartLines", List.of());
            model.addAttribute("totalCents", 0L);
        }
        return "index";
    }

    @PostMapping("/cart/add")
    public String add(@RequestParam String productId,
                      @RequestParam(defaultValue = "1") int quantity) {
        cartService.addItem(USER, productId, quantity);
        return "redirect:/";
    }

    @PostMapping("/checkout")
    public String checkout(Model model) {
        try {
            CheckoutOrder order = checkoutClient.post()
                    .uri("http://checkout-service/api/checkout?user=" + USER)
                    .retrieve()
                    .body(CheckoutOrder.class);
            model.addAttribute("order", order);
        } catch (Exception e) {
            model.addAttribute("error", "下单失败：" + e.getMessage());
        }
        return "order";
    }

    private String banner() {
        Banner banner = productClient.get()
                .uri("http://product-service/api/products/banner")
                .retrieve()
                .body(Banner.class);
        return banner == null ? "" : banner.text();
    }

    private List<CartLine> cartLines(List<Product> products) {
        Map<String, Product> byId = products.stream()
                .collect(Collectors.toMap(Product::getId, Function.identity()));
        return cartService.items(USER).stream()
                .map(item -> toLine(item, byId.get(item.getProductId())))
                .filter(line -> line != null)
                .toList();
    }

    private long totalCents(List<Product> products) {
        return cartLines(products).stream().mapToLong(CartLine::getSubtotalCents).sum();
    }

    private CartLine toLine(CartItem item, Product product) {
        if (product == null) {
            return null;
        }
        return new CartLine(product.getId(), product.getName(), item.getQuantity(),
                product.getPriceCents(), product.getPriceCents() * item.getQuantity());
    }

    public record Banner(String text) {
    }

    @Configuration
    static class HttpClientConfig {
        @Bean
        @LoadBalanced
        RestClient.Builder loadBalancedRestClientBuilder() {
            return RestClient.builder();
        }
    }

    public record CheckoutOrder(String id, long totalCents, List<OrderLine> lines) {
        public String getId() {
            return id;
        }

        public long getTotalCents() {
            return totalCents;
        }

        public List<OrderLine> getLines() {
            return lines;
        }
    }

    public record OrderLine(String productId, String name, int quantity, long subtotalCents) {
        public String getName() {
            return name;
        }

        public int getQuantity() {
            return quantity;
        }

        public long getSubtotalCents() {
            return subtotalCents;
        }
    }

    public record CartLine(String productId, String name, int quantity,
                           long priceCents, long subtotalCents) {
        public String getName() {
            return name;
        }

        public int getQuantity() {
            return quantity;
        }

        public long getSubtotalCents() {
            return subtotalCents;
        }
    }
}
