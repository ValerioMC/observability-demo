package dev.vmcforge.order.model;

public record OrderRequest(
        String productId,
        int quantity,
        String userId
) {
    /**
     * Compact canonical constructor that applies the default "anonymous" userId
     * when none is supplied (null or blank).
     */
    public OrderRequest {
        if (userId == null || userId.isBlank()) {
            userId = "anonymous";
        }
    }
}
