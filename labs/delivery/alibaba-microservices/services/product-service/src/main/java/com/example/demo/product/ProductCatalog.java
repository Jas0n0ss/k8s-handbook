package com.example.demo.product;

import com.example.demo.api.Product;
import org.springframework.stereotype.Component;

import java.util.List;

@Component
public class ProductCatalog {
    private final List<Product> products = List.of(
            new Product("p-100", "云原生帆布包", 12900, "加厚帆布，装得下 14 寸笔记本"),
            new Product("p-200", "Kubernetes 马克杯", 6900, "陶瓷内胆，330ml"),
            new Product("p-300", "机械键盘", 49900, "87 键，热插拔，茶轴"),
            new Product("p-400", "降噪耳机", 89900, "蓝牙 5.4，续航 40 小时")
    );

    public List<Product> all() {
        return products;
    }

    public Product byId(String id) {
        return products.stream()
                .filter(p -> p.getId().equals(id))
                .findFirst()
                .orElse(null);
    }
}
