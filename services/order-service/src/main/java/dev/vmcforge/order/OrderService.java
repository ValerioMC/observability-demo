package dev.vmcforge.order;

import jakarta.annotation.PostConstruct;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.http.MediaType;
import org.springframework.stereotype.Service;
import org.springframework.web.client.RestClient;
import org.springframework.web.client.RestClientException;

import java.util.List;
import java.util.Map;

@Service
public class OrderService {

    private static final Logger log = LoggerFactory.getLogger(OrderService.class);

    private final RestClient.Builder restClientBuilder;

    @Value("${inventory.service.url}")
    private String inventoryServiceUrl;

    @Value("${recommendation.service.url}")
    private String recommendationServiceUrl;

    private RestClient inventoryClient;
    private RestClient recommendationClient;

    public OrderService(RestClient.Builder restClientBuilder) {
        this.restClientBuilder = restClientBuilder;
    }

    @PostConstruct
    public void init() {
        inventoryClient = restClientBuilder
                .baseUrl(inventoryServiceUrl)
                .build();
        recommendationClient = restClientBuilder
                .baseUrl(recommendationServiceUrl)
                .build();
    }

    /**
     * Calls inventory-service GET /inventory/{productId}.
     * Returns a default "out of stock" response on any error.
     */
    public InventoryResponse checkInventory(String productId) {
        log.info("Checking inventory for productId={}", productId);
        try {
            InventoryResponse response = inventoryClient.get()
                    .uri("/inventory/{productId}", productId)
                    .retrieve()
                    .body(InventoryResponse.class);
            if (response == null) {
                log.warn("Null inventory response for productId={}, defaulting to out-of-stock", productId);
                return new InventoryResponse(productId, 0, false);
            }
            log.info("Inventory check for productId={}: available={}, inStock={}", productId, response.available(), response.inStock());
            return response;
        } catch (RestClientException e) {
            log.error("Failed to check inventory for productId={}: {}", productId, e.getMessage());
            return new InventoryResponse(productId, 0, false);
        }
    }

    /**
     * Calls recommendation-agent POST /recommendations with productId and userId.
     * Returns empty recommendations on any error.
     */
    public RecommendationResponse getRecommendations(String productId, String userId) {
        log.info("Fetching recommendations for productId={}, userId={}", productId, userId);
        try {
            Map<String, String> requestBody = Map.of(
                    "product_id", productId,
                    "user_id", userId
            );
            RecommendationResponse response = recommendationClient.post()
                    .uri("/recommendations")
                    .contentType(MediaType.APPLICATION_JSON)
                    .body(requestBody)
                    .retrieve()
                    .body(RecommendationResponse.class);
            if (response == null) {
                log.warn("Null recommendations response for productId={}, userId={}, returning empty", productId, userId);
                return new RecommendationResponse(List.of());
            }
            log.info("Recommendations fetched for productId={}, userId={}: {} items", productId, userId, response.items().size());
            return response;
        } catch (RestClientException e) {
            log.error("Failed to fetch recommendations for productId={}, userId={}: {}", productId, userId, e.getMessage());
            return new RecommendationResponse(List.of());
        }
    }

    // ---------- Inner records ----------

    public record InventoryResponse(
            String productId,
            int available,
            boolean inStock
    ) {}

    public record RecommendationResponse(
            List<String> items
    ) {}
}
