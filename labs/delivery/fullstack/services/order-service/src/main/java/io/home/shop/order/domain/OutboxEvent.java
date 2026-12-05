package io.home.shop.order.domain;

import java.time.LocalDateTime;
import java.util.UUID;

import jakarta.persistence.Column;
import jakarta.persistence.Entity;
import jakarta.persistence.Id;
import jakarta.persistence.PrePersist;
import jakarta.persistence.Table;

@Entity
@Table(name = "outbox_events")
public class OutboxEvent {

    @Id
    @Column(length = 36)
    private String id;

    @Column(name = "aggregate_type", nullable = false, length = 64)
    private String aggregateType;

    @Column(name = "aggregate_id", nullable = false, length = 36)
    private String aggregateId;

    @Column(name = "event_type", nullable = false, length = 64)
    private String eventType;

    @Column(nullable = false, length = 4000)
    private String payload;

    @Column(name = "created_at", nullable = false)
    private LocalDateTime createdAt;

    @Column(name = "published_at")
    private LocalDateTime publishedAt;

    @Column(name = "next_attempt_at", nullable = false)
    private LocalDateTime nextAttemptAt;

    @Column(nullable = false)
    private int attempts;

    @Column(name = "last_error", length = 512)
    private String lastError;

    @Column(name = "trace_parent", length = 64)
    private String traceParent;

    protected OutboxEvent() {
    }

    public OutboxEvent(String aggregateType, String aggregateId, String eventType, String payload) {
        this(aggregateType, aggregateId, eventType, payload, null);
    }

    public OutboxEvent(String aggregateType, String aggregateId, String eventType, String payload,
                       String traceParent) {
        this.id = UUID.randomUUID().toString();
        this.aggregateType = aggregateType;
        this.aggregateId = aggregateId;
        this.eventType = eventType;
        this.payload = payload;
        this.traceParent = traceParent;
        this.attempts = 0;
        this.createdAt = LocalDateTime.now();
        this.nextAttemptAt = this.createdAt;
    }

    @PrePersist
    void onCreate() {
        var now = LocalDateTime.now();
        if (this.createdAt == null) {
            this.createdAt = now;
        }
        if (this.nextAttemptAt == null) {
            this.nextAttemptAt = now;
        }
    }

    public String getTraceParent() {
        return traceParent;
    }

    public void markPublished() {
        this.publishedAt = LocalDateTime.now();
        this.lastError = null;
    }

    /**
     * 指数退避，上限 5 分钟；attempts 从 1 开始。
     */
    public void markFailed(String error) {
        this.attempts++;
        this.lastError = truncate(error);
        this.nextAttemptAt = LocalDateTime.now().plusSeconds(backoffSeconds(this.attempts));
    }

    static long backoffSeconds(int attempts) {
        return Math.min(300L, 1L << Math.min(attempts, 9));
    }

    private static String truncate(String error) {
        if (error == null) {
            return null;
        }
        return error.length() <= 500 ? error : error.substring(0, 500);
    }

    public String getId() {
        return id;
    }

    public String getAggregateId() {
        return aggregateId;
    }

    public String getEventType() {
        return eventType;
    }

    public String getPayload() {
        return payload;
    }

    public int getAttempts() {
        return attempts;
    }

    public LocalDateTime getPublishedAt() {
        return publishedAt;
    }
}
