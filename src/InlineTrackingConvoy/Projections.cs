using System.Linq.Expressions;

namespace InlineTrackingConvoy;

internal static class Projections
{
    // Built once and shared by all threads (expression trees are immutable). What the workloads
    // measure is compiling this tree over and over, as code does when it calls
    // Expression.Compile() or executes an in-memory IQueryable per request.
    //
    // The nested Lines lambda becomes a second dynamic method. It is JIT-compiled when the outer
    // delegate first runs, through DynamicMethod.CreateDelegate.
    public static readonly Expression<Func<Order, OrderDto>> OrderToDto = o => new OrderDto
    {
        Id = o.Id,
        Number = o.Number,
        CreatedUtc = o.CreatedUtc,
        ShippedUtc = o.ShippedUtc,
        Status = o.Status,
        Currency = o.Currency,
        Total = o.Total,
        Tax = o.Tax,
        IsActive = o.IsActive,
        Priority = o.Priority,
        ExternalId = o.ExternalId,
        Notes = o.Notes,
        CustomerId = o.Customer.Id,
        CustomerName = o.Customer.Name,
        CustomerEmail = o.Customer.Email,
        CustomerPhone = o.Customer.Phone,
        CustomerIsVip = o.Customer.IsVip,
        CustomerCity = o.Customer.Address.City,
        CustomerCountry = o.Customer.Address.Country,
        ShippingStreet = o.ShippingAddress.Street,
        ShippingCity = o.ShippingAddress.City,
        ShippingPostalCode = o.ShippingAddress.PostalCode,
        ShippingCountry = o.ShippingAddress.Country,
        LineCount = o.Lines.Count,
        Lines = o.Lines.Select(l => new OrderLineDto
        {
            Id = l.Id,
            ProductId = l.Product.Id,
            Sku = l.Product.Sku,
            ProductName = l.Product.Name,
            Category = l.Product.Category,
            Quantity = l.Quantity,
            UnitPrice = l.UnitPrice,
            Discount = l.Discount,
            LineTotal = l.Quantity * l.UnitPrice - l.Discount,
        }).ToList(),
    };
}
