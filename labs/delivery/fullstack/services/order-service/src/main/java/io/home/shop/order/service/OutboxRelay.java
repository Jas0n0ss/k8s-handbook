package io.home.shop.order.service;

import java.util.concurrent.atomic.AtomicInteger;

import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.scheduling.annotation.Scheduled;
import org.springframework.stereotype.Component;

import jakarta.annotation.PostConstruct;

@Component
public class OutboxRelay {

    private static final Logger log = LoggerFactory.getLogger(OutboxRelay.class);

    private final OutboxService outbox;
    private final AtomicInteger ticks = new AtomicInteger();

    public OutboxRelay(OutboxService outbox) {
        this.outbox = outbox;
    }

    @PostConstruct
    void init() {
        log.info("outbox relay initialized");
    }

    @Scheduled(fixedDelayString = "${shop.outbox.poll-interval-ms:2000}")
    public void publish() {
        try {
            int processed = outbox.publishBatch();
            if (ticks.incrementAndGet() <= 5) {
                log.info("outbox relay tick {}: {} events", ticks.get(), processed);
            }
        } catch (Exception e) {
            log.warn("outbox relay tick failed: {}", e.getMessage());
        }
    }
}
