package io.home.shop.order.service;

import java.time.Duration;
import java.util.List;
import java.util.Map;
import java.util.concurrent.TimeUnit;

import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.kafka.core.KafkaTemplate;
import org.springframework.stereotype.Service;

import io.opentelemetry.api.GlobalOpenTelemetry;
import io.opentelemetry.api.trace.Span;
import io.opentelemetry.api.trace.SpanContext;
import io.opentelemetry.api.trace.StatusCode;
import io.opentelemetry.api.trace.propagation.W3CTraceContextPropagator;
import io.opentelemetry.context.Context;
import io.opentelemetry.context.Scope;
import org.apache.kafka.clients.producer.ProducerRecord;
import org.springframework.transaction.annotation.Transactional;

import com.fasterxml.jackson.core.JsonProcessingException;
import com.fasterxml.jackson.databind.ObjectMapper;

import io.home.shop.order.domain.Order;
import io.home.shop.order.domain.OutboxEvent;
import io.home.shop.order.domain.OutboxEventRepository;
import io.micrometer.core.instrument.Counter;
import io.micrometer.core.instrument.Gauge;
import io.micrometer.core.instrument.MeterRegistry;

/**
 * 事务性 outbox：订单确认和事件入队在同一个数据库事务里提交，
 * relay 再异步把事件推给 Kafka。Kafka 挂了事件不会丢，恢复后重试。
 */
@Service
public class OutboxService {

    private static final Logger log = LoggerFactory.getLogger(OutboxService.class);
    private static final String TOPIC = "order-events";

    private final OutboxEventRepository repository;
    private final KafkaTemplate<String, String> kafka;
    private final ObjectMapper mapper;
    private final int batchSize;
    private final Counter published;
    private final Counter failed;

    public OutboxService(OutboxEventRepository repository,
                         KafkaTemplate<String, String> kafka,
                         ObjectMapper mapper,
                         MeterRegistry registry,
                         @Value("${shop.outbox.batch-size:50}") int batchSize) {
        this.repository = repository;
        this.kafka = kafka;
        this.mapper = mapper;
        this.batchSize = batchSize;
        this.published = Counter.builder("shop_outbox_published_total")
                .description("Outbox events published to Kafka")
                .register(registry);
        this.failed = Counter.builder("shop_outbox_failed_total")
                .description("Outbox publish attempts that failed")
                .register(registry);
        Gauge.builder("shop_outbox_pending", repository,
                        r -> (double) r.countByPublishedAtIsNull())
                .description("Outbox events waiting to be published")
                .register(registry);
    }

    /** 必须由调用方的事务包裹；与订单状态一起提交。 */
    @Transactional
    public void enqueue(Order order) {
        String payload;
        try {
            payload = mapper.writeValueAsString(Map.of(
                    "eventType", "order.confirmed",
                    "orderId", order.getId(),
                    "sku", order.getSku(),
                    "qty", order.getQty(),
                    "amount", order.getAmount(),
                    "currency", order.getCurrency(),
                    "status", order.getStatus().name(),
                    "createdAt", order.getCreatedAt().toString()));
        } catch (JsonProcessingException e) {
            throw new IllegalStateException("serialize order event failed", e);
        }
        repository.save(new OutboxEvent(
                "order", order.getId(), "order.confirmed", payload, TraceContext.currentTraceParent()));
    }

    /**
     * 在事务里用 FOR UPDATE SKIP LOCKED 抢占一批事件，逐条同步发送；
     * 发送失败写回退避时间，下一轮再试。至少一次，消费端需要幂等。
     */
    @Transactional
    public int publishBatch() {
        List<OutboxEvent> events = repository.lockPending(batchSize);
        for (OutboxEvent event : events) {
            Span publish = null;
            try {
                SpanContext origin = TraceContext.parse(event.getTraceParent());
                ProducerRecord<String, String> record =
                        new ProducerRecord<>(TOPIC, event.getAggregateId(), event.getPayload());
                if (origin.isValid()) {
                    publish = GlobalOpenTelemetry.getTracer("order-service")
                            .spanBuilder("outbox.publish")
                            .addLink(origin)
                            .startSpan();
                }
                try (Scope ignored = publish == null ? null : publish.makeCurrent()) {
                    if (publish != null) {
                        W3CTraceContextPropagator.getInstance().inject(
                                Context.current(), record.headers(),
                                (headers, key, value) ->
                                        headers.add(key, value.getBytes(java.nio.charset.StandardCharsets.UTF_8)));
                        kafka.send(record).get(3, TimeUnit.SECONDS);
                    } else {
                        kafka.send(TOPIC, event.getAggregateId(), event.getPayload())
                                .get(3, TimeUnit.SECONDS);
                    }
                }
                if (publish != null) {
                    publish.setStatus(StatusCode.OK);
                }
                event.markPublished();
                published.increment();
            } catch (InterruptedException e) {
                Thread.currentThread().interrupt();
                if (publish != null) {
                    publish.setStatus(StatusCode.ERROR, "interrupted");
                }
                event.markFailed("interrupted");
                failed.increment();
                log.warn("outbox publish interrupted for {}", event.getId());
                break;
            } catch (Exception e) {
                if (publish != null) {
                    publish.recordException(e);
                    publish.setStatus(StatusCode.ERROR, rootMessage(e));
                }
                event.markFailed(rootMessage(e));
                failed.increment();
                log.warn("outbox publish failed for {} attempt {}: {}",
                        event.getId(), event.getAttempts(), rootMessage(e));
            } finally {
                if (publish != null) {
                    publish.end();
                }
            }
        }
        repository.saveAll(events);
        if (!events.isEmpty()) {
            log.info("outbox batch processed: {} events", events.size());
        }
        return events.size();
    }

    private String rootMessage(Throwable e) {
        Throwable root = e;
        while (root.getCause() != null && root.getCause() != root) {
            root = root.getCause();
        }
        return root.getClass().getSimpleName() + ": " + root.getMessage();
    }

    // 保留给测试/运维：下一次重试的间隔由实体计算，这里只暴露一个可读的常量。
    static Duration maxBackoff() {
        return Duration.ofMinutes(5);
    }
}
