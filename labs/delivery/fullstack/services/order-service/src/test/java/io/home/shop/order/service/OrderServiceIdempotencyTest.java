package io.home.shop.order.service;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.verifyNoInteractions;
import static org.mockito.Mockito.when;

import java.math.BigDecimal;
import java.util.Optional;

import org.junit.jupiter.api.Test;
import org.springframework.kafka.core.KafkaTemplate;

import com.fasterxml.jackson.databind.ObjectMapper;

import io.home.shop.order.client.InventoryClient;
import io.home.shop.order.client.PaymentClient;
import io.home.shop.order.config.AppProperties;
import io.home.shop.order.domain.Order;
import io.home.shop.order.domain.OrderRepository;
import io.home.shop.order.dto.CreateOrderRequest;
import io.micrometer.core.instrument.simple.SimpleMeterRegistry;

class OrderServiceIdempotencyTest {

    private final OrderRepository repository = mock(OrderRepository.class);
    private final InventoryClient inventory = mock(InventoryClient.class);
    private final PaymentClient payment = mock(PaymentClient.class);
    @SuppressWarnings("unchecked")
    private final KafkaTemplate<String, String> kafka = mock(KafkaTemplate.class);

    private final AppProperties props = new AppProperties(
            "http://inventory:8080", "http://payment:8080", "CNY",
            new BigDecimal("100000"), new BigDecimal("50000"), 5);

    private OrderService service() {
        return new OrderService(repository, inventory, payment, kafka,
                new ObjectMapper(), props, new SimpleMeterRegistry());
    }

    @Test
    void replaysExistingOrderWithoutCallingDependencies() {
        Order existing = new Order("SKU-001", 1, new BigDecimal("299.00"), "CNY", "key-1");
        existing.confirm("tx-1");
        when(repository.findByIdempotencyKey("key-1")).thenReturn(Optional.of(existing));

        var response = service().create(
                new CreateOrderRequest("SKU-001", 1, new BigDecimal("299.00")), "key-1");

        assertEquals(existing.getId(), response.id());
        assertEquals("tx-1", response.paymentTxId());
        verifyNoInteractions(inventory, payment, kafka);
    }

    @Test
    void rejectsOversizedIdempotencyKey() {
        String key = "x".repeat(65);
        assertThrows(InvalidOrderException.class, () -> service().create(
                new CreateOrderRequest("SKU-001", 1, BigDecimal.TEN), key));
    }
}
