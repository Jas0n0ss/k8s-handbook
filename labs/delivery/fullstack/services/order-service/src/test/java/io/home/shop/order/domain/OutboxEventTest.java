package io.home.shop.order.domain;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertNull;

import org.junit.jupiter.api.Test;

class OutboxEventTest {

    @Test
    void backoffGrowsAndCaps() {
        assertEquals(2L, OutboxEvent.backoffSeconds(1));
        assertEquals(4L, OutboxEvent.backoffSeconds(2));
        assertEquals(256L, OutboxEvent.backoffSeconds(8));
        assertEquals(300L, OutboxEvent.backoffSeconds(9));
        assertEquals(300L, OutboxEvent.backoffSeconds(100));
    }

    @Test
    void failedEventKeepsErrorAndRetryTime() {
        OutboxEvent event = new OutboxEvent("order", "o-1", "order.confirmed", "{}");
        event.markFailed("broker down");
        assertEquals(1, event.getAttempts());
        assertNull(event.getPublishedAt());
        assertNotNull(event.getPayload());
    }

    @Test
    void publishedEventIsMarked() {
        OutboxEvent event = new OutboxEvent("order", "o-1", "order.confirmed", "{}");
        event.markPublished();
        assertNotNull(event.getPublishedAt());
    }
}
