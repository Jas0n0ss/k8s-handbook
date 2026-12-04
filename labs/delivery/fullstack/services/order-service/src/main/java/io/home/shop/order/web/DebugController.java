package io.home.shop.order.web;

import java.util.List;
import java.util.Map;

import org.springframework.beans.factory.ObjectProvider;
import org.springframework.cloud.client.ServiceInstance;
import org.springframework.cloud.client.discovery.DiscoveryClient;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RestController;

import io.home.shop.order.config.AppProperties;

/**
 * 演示/排错接口：确认 Nacos 注册是否生效，以及当前生效的配置。
 */
@RestController
@RequestMapping("/api")
public class DebugController {

    private final ObjectProvider<DiscoveryClient> discoveryClient;
    private final AppProperties properties;

    public DebugController(ObjectProvider<DiscoveryClient> discoveryClient, AppProperties properties) {
        this.discoveryClient = discoveryClient;
        this.properties = properties;
    }

    @GetMapping("/config")
    public AppProperties config() {
        return properties;
    }

    @GetMapping("/debug/peers")
    public Map<String, Object> peers() {
        DiscoveryClient client = discoveryClient.getIfAvailable();
        if (client == null) {
            return Map.of("discovery", "disabled", "services", List.of());
        }
        Map<String, Object> services = new java.util.LinkedHashMap<>();
        for (String name : client.getServices()) {
            List<Map<String, Object>> instances = client.getInstances(name).stream()
                    .map(this::describe)
                    .toList();
            services.put(name, instances);
        }
        return Map.of("discovery", client.description(), "services", services);
    }

    private Map<String, Object> describe(ServiceInstance instance) {
        return Map.of(
                "instanceId", instance.getInstanceId(),
                "host", instance.getHost(),
                "port", instance.getPort(),
                "metadata", instance.getMetadata());
    }
}
