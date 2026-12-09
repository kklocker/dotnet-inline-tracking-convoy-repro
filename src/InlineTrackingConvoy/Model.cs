namespace InlineTrackingConvoy;

// A small synthetic domain with a DTO projection shaped like what object mappers generate
// (flattening plus a nested collection). Every member access in the projection is a tiny
// method, such as an auto-property getter or setter or a constructor, that the JIT inlines
// into the compiled lambda. With DOTNET_ProfApi_RejitOnAttach=1, each successful inline is
// one JITInlineTrackingMap::AddInlining call, which takes the process-wide lock s_mapCrst.

public enum OrderStatus
{
    Draft,
    Placed,
    Paid,
    Shipped,
    Delivered,
    Cancelled,
}

public sealed class Address
{
    public string Street { get; set; } = "";
    public string City { get; set; } = "";
    public string PostalCode { get; set; } = "";
    public string Country { get; set; } = "";
}

public sealed class Customer
{
    public int Id { get; set; }
    public string Name { get; set; } = "";
    public string Email { get; set; } = "";
    public string Phone { get; set; } = "";
    public bool IsVip { get; set; }
    public Address Address { get; set; } = new();
}

public sealed class Product
{
    public int Id { get; set; }
    public string Sku { get; set; } = "";
    public string Name { get; set; } = "";
    public string Category { get; set; } = "";
}

public sealed class OrderLine
{
    public int Id { get; set; }
    public Product Product { get; set; } = new();
    public int Quantity { get; set; }
    public decimal UnitPrice { get; set; }
    public decimal Discount { get; set; }
}

public sealed class Order
{
    public int Id { get; set; }
    public string Number { get; set; } = "";
    public DateTime CreatedUtc { get; set; }
    public DateTime? ShippedUtc { get; set; }
    public OrderStatus Status { get; set; }
    public string Currency { get; set; } = "";
    public decimal Total { get; set; }
    public decimal Tax { get; set; }
    public bool IsActive { get; set; }
    public int Priority { get; set; }
    public Guid ExternalId { get; set; }
    public string? Notes { get; set; }
    public Customer Customer { get; set; } = new();
    public Address ShippingAddress { get; set; } = new();
    public List<OrderLine> Lines { get; set; } = [];
}

// DTOs have no property initializers, which keeps their constructors trivial and inlineable.
public sealed class OrderLineDto
{
    public int Id { get; set; }
    public int ProductId { get; set; }
    public string? Sku { get; set; }
    public string? ProductName { get; set; }
    public string? Category { get; set; }
    public int Quantity { get; set; }
    public decimal UnitPrice { get; set; }
    public decimal Discount { get; set; }
    public decimal LineTotal { get; set; }
}

public sealed class OrderDto
{
    public int Id { get; set; }
    public string? Number { get; set; }
    public DateTime CreatedUtc { get; set; }
    public DateTime? ShippedUtc { get; set; }
    public OrderStatus Status { get; set; }
    public string? Currency { get; set; }
    public decimal Total { get; set; }
    public decimal Tax { get; set; }
    public bool IsActive { get; set; }
    public int Priority { get; set; }
    public Guid ExternalId { get; set; }
    public string? Notes { get; set; }
    public int CustomerId { get; set; }
    public string? CustomerName { get; set; }
    public string? CustomerEmail { get; set; }
    public string? CustomerPhone { get; set; }
    public bool CustomerIsVip { get; set; }
    public string? CustomerCity { get; set; }
    public string? CustomerCountry { get; set; }
    public string? ShippingStreet { get; set; }
    public string? ShippingCity { get; set; }
    public string? ShippingPostalCode { get; set; }
    public string? ShippingCountry { get; set; }
    public int LineCount { get; set; }
    public List<OrderLineDto>? Lines { get; set; }
}
