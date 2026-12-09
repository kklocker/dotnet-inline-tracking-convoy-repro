namespace InlineTrackingConvoy;

internal static class SampleData
{
    public static List<Order> CreateOrders(int count, int linesPerOrder = 3)
    {
        var baseTime = new DateTime(2024, 1, 1, 0, 0, 0, DateTimeKind.Utc);
        var orders = new List<Order>(count);
        for (int i = 1; i <= count; i++)
        {
            var lines = new List<OrderLine>(linesPerOrder);
            for (int j = 1; j <= linesPerOrder; j++)
            {
                lines.Add(new OrderLine
                {
                    Id = (i * 100) + j,
                    Product = new Product
                    {
                        Id = j,
                        Sku = $"SKU-{j:000}",
                        Name = $"Product {j}",
                        Category = j % 2 == 0 ? "Hardware" : "Software",
                    },
                    Quantity = j,
                    UnitPrice = 10m * j,
                    Discount = j == 1 ? 1m : 0m,
                });
            }

            orders.Add(new Order
            {
                Id = i,
                Number = $"ORD-{i:00000}",
                CreatedUtc = baseTime.AddHours(i),
                ShippedUtc = i % 3 == 0 ? null : baseTime.AddDays(1).AddHours(i),
                Status = (OrderStatus)(i % 6),
                Currency = "EUR",
                Total = lines.Sum(l => (l.Quantity * l.UnitPrice) - l.Discount),
                Tax = 2.5m,
                IsActive = i % 4 != 0,
                Priority = i % 5,
                ExternalId = new Guid(i, 0, 0, new byte[8]),
                Notes = i % 2 == 0 ? null : "note",
                Customer = new Customer
                {
                    Id = 1000 + i,
                    Name = $"Customer {i}",
                    Email = $"customer{i}@example.com",
                    Phone = "+00 000 0000",
                    IsVip = i % 7 == 0,
                    Address = new Address { Street = "1 Main Street", City = "Springfield", PostalCode = "00000", Country = "XX" },
                },
                ShippingAddress = new Address { Street = "2 Side Street", City = "Shelbyville", PostalCode = "00001", Country = "XX" },
                Lines = lines,
            });
        }

        return orders;
    }
}
