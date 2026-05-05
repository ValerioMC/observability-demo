package dev.vmcforge.order;

import dev.vmcforge.order.model.ApiError;
import dev.vmcforge.order.model.Order;
import dev.vmcforge.order.model.OrderRequest;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.http.HttpStatus;
import org.springframework.http.ResponseEntity;
import org.springframework.web.bind.annotation.*;

import java.time.Instant;
import java.util.List;
import java.util.UUID;

@RestController
@RequestMapping("/orders")
public class OrderController {

    private static final Logger log = LoggerFactory.getLogger(OrderController.class);

    private final OrderService orderService;

    public OrderController(OrderService orderService) {
        this.orderService = orderService;
    }

    /**
     * Creates a new order. Checks inventory and fetches recommendations
     * before returning the full order response.
     */
    @PostMapping
    public ResponseEntity<OrderResponse> createOrder(@RequestBody OrderRequest request) {
        if (request.productId() == null || request.productId().isBlank()) {
            throw new IllegalArgumentException("productId must not be blank");
        }
        if (request.quantity() <= 0) {
            throw new IllegalArgumentException("quantity must be greater than 0");
        }

        OrderService.InventoryResponse inventory = orderService.checkInventory(request.productId());
        OrderService.RecommendationResponse recommendations = orderService.getRecommendations(
                request.productId(), request.userId());

        Order order = Order.create(request.productId(), request.quantity(), request.userId());

        log.info("Created order {} for product {}", order.orderId(), order.productId());

        OrderResponse response = new OrderResponse(order, inventory, recommendations);
        return ResponseEntity.status(HttpStatus.CREATED).body(response);
    }

    /**
     * Returns a mock order by ID for demo/smoke-test purposes.
     */
    @GetMapping("/{id}")
    public ResponseEntity<OrderResponse> getOrder(@PathVariable String id) {
        UUID orderId;
        try {
            orderId = UUID.fromString(id);
        } catch (IllegalArgumentException e) {
            throw new IllegalArgumentException("Invalid order ID format: " + id);
        }

        Order mockOrder = new Order(
                orderId,
                "PRODUCT-DEMO-001",
                1,
                "anonymous",
                "CREATED",
                Instant.now()
        );
        OrderService.InventoryResponse mockInventory =
                new OrderService.InventoryResponse("PRODUCT-DEMO-001", 42, true);
        OrderService.RecommendationResponse mockRecommendations =
                new OrderService.RecommendationResponse(List.of("PRODUCT-DEMO-002", "PRODUCT-DEMO-003"));

        return ResponseEntity.ok(new OrderResponse(mockOrder, mockInventory, mockRecommendations));
    }

    /**
     * Simple liveness endpoint separate from the actuator health check.
     */
    @GetMapping("/health/live")
    public ResponseEntity<String> liveness() {
        return ResponseEntity.ok("OK");
    }

    // ---------- Response record ----------

    public record OrderResponse(
            Order order,
            OrderService.InventoryResponse inventory,
            OrderService.RecommendationResponse recommendations
    ) {}

    // ---------- Global exception handler ----------

    @RestControllerAdvice
    static class GlobalExceptionHandler {

        private static final Logger log = LoggerFactory.getLogger(GlobalExceptionHandler.class);

        @ExceptionHandler(IllegalArgumentException.class)
        public ResponseEntity<ApiError> handleIllegalArgument(IllegalArgumentException ex) {
            log.warn("Bad request: {}", ex.getMessage());
            return ResponseEntity
                    .status(HttpStatus.BAD_REQUEST)
                    .body(ApiError.of("BAD_REQUEST", ex.getMessage()));
        }

        @ExceptionHandler(Exception.class)
        public ResponseEntity<ApiError> handleUnexpected(Exception ex) {
            log.error("Unhandled exception: {}", ex.getMessage(), ex);
            return ResponseEntity
                    .status(HttpStatus.INTERNAL_SERVER_ERROR)
                    .body(ApiError.of("INTERNAL_SERVER_ERROR", "An unexpected error occurred"));
        }
    }
}
