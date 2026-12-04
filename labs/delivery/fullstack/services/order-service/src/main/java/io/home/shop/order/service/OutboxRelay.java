package io.home.shop.order.service;

import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.scheduling.annotation.Scheduled;
import org.springframework.stereotype.Component;

@Component
public class OutboxRelay {

    private static final Logger log = LoggerFactory.getLogger(OutboxRelay.class);

    private final OutboxService outbox;

    public OutboxRelay(OutboxService outbox) {
        this.outbox = outbox;
    }

    @Scheduled(fixedDelayString = "${shop.outbox.poll-interval-ms:2000}")
    public void publish() {
        try {
            outbox.publishBatch();
        } catch (Exception e) {
            log.warn("outbox relay tick failed: {}", e.getMessage());
        }
    }
}
