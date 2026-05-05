package dev.vmcforge.order.model;

import java.time.Instant;
import java.util.UUID;

public record Order(
        UUID orderId,
        String productId,
        int quantity,
        String userId,
        String status,
        Instant createdAt
) {
    /**
     * Factory method that creates a new Order with a generated orderId,
     * status "CREATED", and createdAt set to now.
     */
    public static Order create(String productId, int quantity, String userId) {
        return new Order(
                UUID.randomUUID(),
                productId,
                quantity,
                userId,
                "CREATED",
                Instant.now()
        );
    }
}
