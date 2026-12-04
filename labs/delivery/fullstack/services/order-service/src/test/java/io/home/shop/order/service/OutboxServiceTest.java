package io.home.shop.order.service;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.mockito.ArgumentMatchers.anyList;
import static org.mockito.ArgumentMatchers.anyString;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.verify;
import static org.mockito.Mockito.when;

import java.util.List;
import java.util.concurrent.CompletableFuture;

import org.junit.jupiter.api.Test;
import org.springframework.kafka.core.KafkaTemplate;
import org.springframework.kafka.support.SendResult;

import com.fasterxml.jackson.databind.ObjectMapper;

import io.home.shop.order.domain.OutboxEvent;
import io.home.shop.order.domain.OutboxEventRepository;
import io.micrometer.core.instrument.simple.SimpleMeterRegistry;

class OutboxServiceTest {

    private final OutboxEventRepository repository = mock(OutboxEventRepository.class);
    @SuppressWarnings("unchecked")
    private final KafkaTemplate<String, String> kafka = mock(KafkaTemplate.class);

    private OutboxService service() {
        return new OutboxService(repository, kafka, new ObjectMapper(),
                new SimpleMeterRegistry(), 10);
    }

    @Test
    void successfulSendMarksEventPublished() {
        OutboxEvent event = new OutboxEvent("order", "o-1", "order.confirmed", "{\"orderId\":\"o-1\"}");
        when(repository.lockPending(10)).thenReturn(List.of(event));
        CompletableFuture<SendResult<String, String>> ok = CompletableFuture.completedFuture(null);
        when(kafka.send(anyString(), anyString(), anyString())).thenReturn(ok);

        int processed = service().publishBatch();

        assertEquals(1, processed);
        assertNotNull(event.getPublishedAt());
        verify(repository).saveAll(anyList());
    }

    @Test
    void failedSendKeepsEventForRetry() {
        OutboxEvent event = new OutboxEvent("order", "o-2", "order.confirmed", "{\"orderId\":\"o-2\"}");
        when(repository.lockPending(10)).thenReturn(List.of(event));
        CompletableFuture<SendResult<String, String>> failed =
                CompletableFuture.failedFuture(new RuntimeException("broker down"));
        when(kafka.send(anyString(), anyString(), anyString())).thenReturn(failed);

        service().publishBatch();

        assertNull(event.getPublishedAt());
        assertEquals(1, event.getAttempts());
        verify(repository).saveAll(anyList());
    }
}
