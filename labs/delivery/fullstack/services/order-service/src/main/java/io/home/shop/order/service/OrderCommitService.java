package io.home.shop.order.service;

import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;

import io.home.shop.order.domain.Order;
import io.home.shop.order.domain.OrderRepository;

/**
 * 订单确认与 outbox 入队必须同一个事务：要么都成功，要么都不落库。
 */
@Service
public class OrderCommitService {

    private final OrderRepository repository;
    private final OutboxService outbox;

    public OrderCommitService(OrderRepository repository, OutboxService outbox) {
        this.repository = repository;
        this.outbox = outbox;
    }

    @Transactional
    public void confirmAndEnqueue(Order order, String txId) {
        order.confirm(txId);
        repository.save(order);
        outbox.enqueue(order);
    }
}
