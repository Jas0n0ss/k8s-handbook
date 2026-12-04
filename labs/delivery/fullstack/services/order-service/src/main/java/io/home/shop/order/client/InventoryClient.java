package io.home.shop.order.client;

import java.time.Duration;
import java.util.Map;

import org.springframework.http.MediaType;
import org.springframework.http.client.SimpleClientHttpRequestFactory;
import org.springframework.stereotype.Component;
import org.springframework.web.client.ResourceAccessException;
import org.springframework.web.client.RestClient;
import org.springframework.web.client.RestClientResponseException;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;

import io.home.shop.order.config.AppProperties;

@Component
public class InventoryClient {

    private final RestClient client;
    private final ObjectMapper mapper;

    public InventoryClient(AppProperties properties, ObjectMapper mapper) {
        var factory = new SimpleClientHttpRequestFactory();
        factory.setConnectTimeout(Duration.ofSeconds(1));
        factory.setReadTimeout(Duration.ofSeconds(3));
        this.client = RestClient.builder()
                .baseUrl(properties.inventoryUrl())
                .requestFactory(factory)
                .build();
        this.mapper = mapper;
    }

    public void reserve(String sku, int qty) {
        try {
            client.post()
                    .uri("/reserve")
                    .contentType(MediaType.APPLICATION_JSON)
                    .body(Map.of("sku", sku, "qty", qty))
                    .retrieve()
                    .toBodilessEntity();
        } catch (RestClientResponseException e) {
            if (e.getStatusCode().value() == 409) {
                throw new InsufficientStockException("insufficient stock for " + sku, remaining(e.getResponseBodyAsString()));
            }
            throw new DependencyException("inventory service returned " + e.getStatusCode(), e);
        } catch (ResourceAccessException e) {
            throw new DependencyException("inventory service unreachable", e);
        }
    }

    /** 补偿动作失败只记录，不影响主流程的错误返回。 */
    public void release(String sku, int qty) {
        try {
            client.post()
                    .uri("/release")
                    .contentType(MediaType.APPLICATION_JSON)
                    .body(Map.of("sku", sku, "qty", qty))
                    .retrieve()
                    .toBodilessEntity();
        } catch (RuntimeException ignored) {
            // 生产应写入补偿任务表并由定时任务重试
        }
    }

    private int remaining(String body) {
        try {
            JsonNode node = mapper.readTree(body);
            return node.path("remaining").asInt(0);
        } catch (Exception e) {
            return 0;
        }
    }
}
