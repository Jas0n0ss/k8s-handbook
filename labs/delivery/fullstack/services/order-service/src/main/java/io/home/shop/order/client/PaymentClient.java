package io.home.shop.order.client;

import java.math.BigDecimal;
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
import io.home.shop.order.dto.PaymentResponse;

@Component
public class PaymentClient {

    private final RestClient client;
    private final ObjectMapper mapper;

    public PaymentClient(AppProperties properties, ObjectMapper mapper) {
        var factory = new SimpleClientHttpRequestFactory();
        factory.setConnectTimeout(Duration.ofSeconds(1));
        factory.setReadTimeout(Duration.ofSeconds(3));
        this.client = RestClient.builder()
                .baseUrl(properties.paymentUrl())
                .requestFactory(factory)
                .build();
        this.mapper = mapper;
    }

    public PaymentResponse charge(String orderId, BigDecimal amount, String currency) {
        try {
            return client.post()
                    .uri("/charge")
                    .contentType(MediaType.APPLICATION_JSON)
                    .body(Map.of("orderId", orderId, "amount", amount, "currency", currency))
                    .retrieve()
                    .body(PaymentResponse.class);
        } catch (RestClientResponseException e) {
            if (e.getStatusCode().value() == 402) {
                throw new PaymentDeclinedException(reason(e.getResponseBodyAsString()));
            }
            throw new DependencyException("payment service returned " + e.getStatusCode(), e);
        } catch (ResourceAccessException e) {
            throw new DependencyException("payment service unreachable", e);
        }
    }

    private String reason(String body) {
        try {
            JsonNode node = mapper.readTree(body);
            return node.path("reason").asText("declined");
        } catch (Exception e) {
            return "declined";
        }
    }
}
