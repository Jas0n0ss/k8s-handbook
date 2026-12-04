package io.home.shop.order.domain;

import java.util.List;
import java.util.Optional;

import org.springframework.data.jpa.repository.JpaRepository;

public interface OrderRepository extends JpaRepository<Order, String> {

    List<Order> findTop20ByOrderByCreatedAtDesc();

    Optional<Order> findByIdempotencyKey(String idempotencyKey);
}
