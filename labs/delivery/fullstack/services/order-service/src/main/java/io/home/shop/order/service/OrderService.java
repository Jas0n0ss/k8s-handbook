package io.home.shop.order.service;

import java.util.List;
import java.util.Map;

import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.kafka.core.KafkaTemplate;
import org.springframework.stereotype.Service;

import com.fasterxml.jackson.databind.ObjectMapper;

import io.home.shop.order.client.DependencyException;
import io.home.shop.order.client.InsufficientStockException;
import io.home.shop.order.client.InventoryClient;
import io.home.shop.order.client.PaymentClient;
import io.home.shop.order.client.PaymentDeclinedException;
import io.home.shop.order.config.AppProperties;
import io.home.shop.order.domain.Order;
import io.home.shop.order.domain.OrderRepository;
import io.home.shop.order.dto.CreateOrderRequest;
import io.home.shop.order.dto.OrderResponse;
import io.home.shop.order.dto.PaymentResponse;
import io.micrometer.core.instrument.Counter;
import io.micrometer.core.instrument.MeterRegistry;

/**
 * 下单是一个跨服务的过程：预占库存 → 扣款 → 落单。任何一步失败都要显式补偿，
 * 并让订单状态可查询，而不是把异常吞掉。
 */
@Service
public class OrderService {

    private static final Logger log = LoggerFactory.getLogger(OrderService.class);
    private static final String TOPIC = "order-events";

    private final OrderRepository repository;
    private final InventoryClient inventory;
    private final PaymentClient payment;
    private final KafkaTemplate<String, String> kafka;
    private final ObjectMapper mapper;
    private final AppProperties properties;
    private final MeterRegistry meterRegistry;

    public OrderService(OrderRepository repository,
                        InventoryClient inventory,
                        PaymentClient payment,
                        KafkaTemplate<String, String> kafka,
                        ObjectMapper mapper,
                        AppProperties properties,
                        MeterRegistry meterRegistry) {
        this.repository = repository;
        this.inventory = inventory;
        this.payment = payment;
        this.kafka = kafka;
        this.mapper = mapper;
        this.properties = properties;
        this.meterRegistry = meterRegistry;
    }

    public OrderResponse create(CreateOrderRequest request) {
        OrderPolicy.validate(request, properties);

        // 先落 PENDING：即使后面的 RPC 超时，也能通过订单号查到发生过什么。
        Order order = new Order(request.sku(), request.qty(), request.amount(), properties.currency());
        repository.save(order);

        boolean reserved = false;
        try {
            inventory.reserve(request.sku(), request.qty());
            reserved = true;

            PaymentResponse paid = payment.charge(order.getId(), request.amount(), properties.currency());
            if (paid == null || !"SUCCEEDED".equals(paid.status())) {
                throw new PaymentDeclinedException(paid == null ? "empty payment response" : paid.reason());
            }

            order.confirm(paid.txId());
            repository.save(order);
            count("confirmed");
            publish(order);
            return OrderResponse.from(order);
        } catch (InsufficientStockException e) {
            order.reject("insufficient stock");
            repository.save(order);
            count("rejected");
            throw e;
        } catch (PaymentDeclinedException e) {
            compensate(order, reserved, "payment declined: " + e.getReason());
            count("payment_declined");
            throw e;
        } catch (RuntimeException e) {
            log.error("order {} failed", order.getId(), e);
            compensate(order, reserved, "dependency failure");
            count("failed");
            throw e instanceof DependencyException ? e : new DependencyException("order failed", e);
        }
    }

    public OrderResponse get(String id) {
        return repository.findById(id)
                .map(OrderResponse::from)
                .orElseThrow(() -> new OrderNotFoundException(id));
    }

    public List<OrderResponse> recent() {
        return repository.findTop20ByOrderByCreatedAtDesc().stream()
                .map(OrderResponse::from)
                .toList();
    }

    private void compensate(Order order, boolean reserved, String reason) {
        if (reserved) {
            inventory.release(order.getSku(), order.getQty());
        }
        order.fail(reason);
        repository.save(order);
    }

    private void publish(Order order) {
        try {
            String event = mapper.writeValueAsString(Map.of(
                    "orderId", order.getId(),
                    "sku", order.getSku(),
                    "qty", order.getQty(),
                    "amount", order.getAmount(),
                    "currency", order.getCurrency(),
                    "status", order.getStatus().name(),
                    "createdAt", order.getCreatedAt().toString()));
            kafka.send(TOPIC, order.getId(), event)
                    .whenComplete((result, ex) -> {
                        if (ex != null) {
                            log.warn("publish order {} failed: {}", order.getId(), ex.getMessage());
                        }
                    });
        } catch (Exception e) {
            log.warn("serialize order event failed: {}", e.getMessage());
        }
    }

    private void count(String status) {
        Counter.builder("shop_orders_total")
                .description("Orders by final status")
                .tag("status", status)
                .register(meterRegistry)
                .increment();
    }
}
