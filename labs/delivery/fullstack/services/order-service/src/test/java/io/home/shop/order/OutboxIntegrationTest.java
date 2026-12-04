package io.home.shop.order;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.math.BigDecimal;
import java.time.Duration;
import java.util.List;
import java.util.Map;
import java.util.UUID;
import java.util.concurrent.TimeUnit;

import org.apache.kafka.clients.admin.AdminClient;
import org.apache.kafka.clients.admin.AdminClientConfig;
import org.apache.kafka.clients.admin.NewTopic;
import org.apache.kafka.clients.consumer.ConsumerConfig;
import org.apache.kafka.clients.consumer.ConsumerRecord;
import org.apache.kafka.clients.consumer.KafkaConsumer;
import org.apache.kafka.common.serialization.StringDeserializer;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.test.context.DynamicPropertyRegistry;
import org.springframework.test.context.DynamicPropertySource;
import org.testcontainers.containers.MySQLContainer;
import org.testcontainers.junit.jupiter.Container;
import org.testcontainers.junit.jupiter.Testcontainers;
import org.testcontainers.kafka.ConfluentKafkaContainer;
import org.testcontainers.utility.DockerImageName;

import io.home.shop.order.domain.Order;
import io.home.shop.order.domain.OrderRepository;
import io.home.shop.order.domain.OrderStatus;
import io.home.shop.order.domain.OutboxEvent;
import io.home.shop.order.domain.OutboxEventRepository;
import io.home.shop.order.service.OrderCommitService;

/**
 * 真实 MySQL + 真实 Kafka：验证 Flyway、FOR UPDATE SKIP LOCKED、订单确认与 outbox 同事务、
 * relay 投递到 order-events。
 */
@SpringBootTest(properties = {
        "spring.config.import=",
        "spring.cloud.nacos.discovery.enabled=false",
        "spring.cloud.nacos.config.enabled=false",
        "spring.cloud.service-registry.auto-registration.enabled=false",
        "logging.level.com.alibaba.nacos=ERROR"
})
@Testcontainers(disabledWithoutDocker = true)
class OutboxIntegrationTest {

    @Container
    static final MySQLContainer<?> MYSQL = new MySQLContainer<>(DockerImageName.parse("mysql:8.4"))
            .withDatabaseName("shop")
            .withUsername("shop")
            .withPassword("shop");

    @Container
    static final ConfluentKafkaContainer KAFKA =
            new ConfluentKafkaContainer(DockerImageName.parse("confluentinc/cp-kafka:7.6.1"));

    @DynamicPropertySource
    static void properties(DynamicPropertyRegistry registry) {
        registry.add("spring.datasource.url", MYSQL::getJdbcUrl);
        registry.add("spring.datasource.username", MYSQL::getUsername);
        registry.add("spring.datasource.password", MYSQL::getPassword);
        registry.add("spring.kafka.bootstrap-servers", KAFKA::getBootstrapServers);
    }

    @Autowired
    private OrderRepository orders;

    @Autowired
    private OutboxEventRepository outbox;

    @Autowired
    private OrderCommitService commitService;

    @BeforeEach
    void clean() {
        outbox.deleteAll();
        orders.deleteAll();
    }

    @Test
    void schedulerPublishesOutboxToRealKafka() throws Exception {
        createTopic();

        try (KafkaConsumer<String, String> consumer = new KafkaConsumer<>(consumerProps())) {
            consumer.subscribe(List.of("order-events"));
            consumer.poll(Duration.ofMillis(500));

            Order order = new Order("SKU-001", 1, new BigDecimal("299.00"), "CNY", "it-key-1");
            orders.saveAndFlush(order);
            commitService.confirmAndEnqueue(order, "tx-it-1");

            assertEquals(OrderStatus.CONFIRMED,
                    orders.findById(order.getId()).orElseThrow().getStatus());
            assertEquals(1, outbox.count());

            // 不直接调用 publishBatch：等 @Scheduled relay 自己把事件发出去。
            OutboxEvent event = awaitPublished(Duration.ofSeconds(20));
            assertNotNull(event.getPublishedAt());

            ConsumerRecord<String, String> found = pollFor(consumer, order.getId());
            assertNotNull(found, "Kafka 没有收到 outbox 事件");
            assertEquals(order.getId(), found.key());
            assertTrue(found.value().contains("order.confirmed"));
            assertTrue(found.value().contains("SKU-001"));
        }
    }

    private OutboxEvent awaitPublished(Duration timeout) throws InterruptedException {
        long deadline = System.nanoTime() + timeout.toNanos();
        while (System.nanoTime() < deadline) {
            var events = outbox.findAll();
            if (!events.isEmpty() && events.get(0).getPublishedAt() != null) {
                return events.get(0);
            }
            Thread.sleep(500);
        }
        return outbox.findAll().stream().findFirst().orElse(null);
    }

    private void createTopic() throws Exception {
        try (AdminClient admin = AdminClient.create(Map.<String, Object>of(
                AdminClientConfig.BOOTSTRAP_SERVERS_CONFIG, KAFKA.getBootstrapServers()))) {
            admin.createTopics(List.of(new NewTopic("order-events", 1, (short) 1)))
                    .all().get(10, TimeUnit.SECONDS);
        } catch (Exception e) {
            // topic 已存在时忽略；测试重点是 relay，不是建 topic
        }
    }

    private ConsumerRecord<String, String> pollFor(KafkaConsumer<String, String> consumer, String key) {
        long deadline = System.nanoTime() + Duration.ofSeconds(20).toNanos();
        while (System.nanoTime() < deadline) {
            for (ConsumerRecord<String, String> record : consumer.poll(Duration.ofMillis(500))) {
                if (key.equals(record.key())) {
                    return record;
                }
            }
        }
        return null;
    }

    private Map<String, Object> consumerProps() {
        return Map.<String, Object>of(
                ConsumerConfig.BOOTSTRAP_SERVERS_CONFIG, KAFKA.getBootstrapServers(),
                ConsumerConfig.GROUP_ID_CONFIG, "outbox-it-" + UUID.randomUUID(),
                ConsumerConfig.KEY_DESERIALIZER_CLASS_CONFIG, StringDeserializer.class.getName(),
                ConsumerConfig.VALUE_DESERIALIZER_CLASS_CONFIG, StringDeserializer.class.getName(),
                ConsumerConfig.AUTO_OFFSET_RESET_CONFIG, "earliest",
                ConsumerConfig.ENABLE_AUTO_COMMIT_CONFIG, "false");
    }
}
