package com.example.demo.product;

import org.springframework.beans.factory.annotation.Value;
import org.springframework.cloud.context.config.annotation.RefreshScope;
import org.springframework.stereotype.Service;

@Service
@RefreshScope
public class BannerService {
    @Value("${demo.banner:默认横幅：Spring Cloud Alibaba 实战}")
    private String banner;

    public String text() {
        return banner;
    }
}
