package com.example.demo.product;

import com.example.demo.api.Product;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.http.HttpStatus;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.PathVariable;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RestController;
import org.springframework.web.server.ResponseStatusException;

import java.util.List;

@RestController
@RequestMapping("/api/products")
public class ProductController {
    private final ProductCatalog catalog;
    private final BannerService bannerService;

    public ProductController(ProductCatalog catalog, BannerService bannerService) {
        this.catalog = catalog;
        this.bannerService = bannerService;
    }

    @GetMapping
    public List<Product> list() {
        return catalog.all();
    }

    @GetMapping("/{id}")
    public Product get(@PathVariable String id) {
        Product product = catalog.byId(id);
        if (product == null) {
            throw new ResponseStatusException(HttpStatus.NOT_FOUND, "product not found: " + id);
        }
        return product;
    }

    @GetMapping("/banner")
    public Banner banner() {
        return new Banner(bannerService.text());
    }

    public record Banner(String text) {
    }
}
