package dev.vmcforge.order.model;

import java.time.Instant;

public record ApiError(
        String code,
        String message,
        Instant timestamp
) {
    /**
     * Factory method that creates an ApiError with the current timestamp.
     */
    public static ApiError of(String code, String message) {
        return new ApiError(code, message, Instant.now());
    }
}
